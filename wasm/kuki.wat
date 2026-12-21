;; Kuki.Schmuki.Tisipuki:// @NoSocial.Net, the WebAssembly version.
;;
;; The whole app is this one file, written by hand in the WebAssembly text format: the page with its
;; styles, the polling schedule, every statistic and all number and date formatting. It is assembled
;; into kuki.wasm with the WebAssembly reference interpreter (github.com/WebAssembly/spec), and nothing else:
;;
;;     wasm -d kuki.wat -o kuki.wasm
;;
;; The build (.github/workflows/dist.yml) does exactly this on every push; kuki.wasm is not kept in the repository.
;;
;; WebAssembly cannot reach the network, the clock or the page by itself, so index.html gives it five
;; small host functions for exactly that, and nothing more: the clock (now, epoch), setting a part of the
;; page (html), adding a log row (row) and sending one request (probe). Everything else happens in here.
;;
;; Like the JavaScript version: every second, one request to each of the two AWS checkip hosts, both at
;; once; each request cut off after 2 s connect plus 2 s response; timeouts and errors counted as 4000 ms;
;; aggregates with avg, sample standard deviation, 1σ/2σ/3σ percentiles (linear interpolation), min and
;; max; send-interval jitter and RFC 3550 RTT jitter; a log, newest first.

(module
  (import "host" "now"   (func $now   (result f64)))                  ;; performance.now(), ms
  (import "host" "epoch" (func $epoch (result f64)))                  ;; Date.now(), ms since 1970
  (import "host" "html"  (func $html  (param i32 i32 i32)))           ;; id (NUL-terminated, "" = body), bytes, length
  (import "host" "row"   (func $row   (param i32 i32 i32)))           ;; a new log row on top: id, cells, length
  (import "host" "probe" (func $probe (param i32 i32)))               ;; send: lane, sequence number; answers in $result

  ;; ---------- memory layout ----------
  ;; 0x0100  inbuf: the host puts a response body here (up to 64 bytes) before calling $result
  ;; 0x0180  idbuf: ids built on the fly ("r1-42")
  ;; 0x0800  two lanes, 128 bytes each (fields below)
  ;; 0x0900  the average queue of each lane, 32 bytes each
  ;; 0x0A00  five series, 32 bytes each: count, running mean, running sum of squares (Welford)
  ;; 0x0C00  send times of the requests out, 64 per lane
  ;; 0x0F80  digits, written backwards
  ;; 0x1000  ids and texts
  ;; 0x4000  the page
  ;; 0x10000 the output buffer: what goes to the page next
  ;; 0x100000 the series' samples, kept sorted, 1 MiB (131072 samples, 36 hours) each
  (memory (export "memory") 96)
  (global $inbuf (export "inbuf") i32 (i32.const 0x0100))

  ;; lane fields
  ;;  0 seq  4 inflight  8 ok  12 timeouts  16 errors  20 done  24 ip changes  28 ip length
  ;; 32 Σ sent (f64)  40 Σ read (f64)  48 RTT jitter (f64, -1 = none yet)  56 previous RTT (f64, -1 = none)
  ;; 64 Σ |ΔRTT| (f64)  72 count of ΔRTT  80 last address (48 bytes)
  ;; Lane 0 is IPv6, lane 1 is IPv4. Series 2L is lane L's response, 2L+1 its RTT, 4 the send interval.

  (global $op       (mut i32) (i32.const 0x10000))   ;; where the next output byte goes
  (global $paused   (mut i32) (i32.const 0))
  (global $tick_no  (mut i32) (i32.const 0))
  (global $total    (mut i32) (i32.const 0))
  (global $anchor   (mut f64) (f64.const 0))
  (global $started  (mut f64) (f64.const 0))
  (global $last_send (mut f64) (f64.const -1))

  ;; ---------- ids (lane L's id is the lane-0 id + 16·L) ----------
  (data (i32.const 0x1000) "\00")
  (data (i32.const 0x1010) "ip6\00")    (data (i32.const 0x1020) "ip4\00")
  (data (i32.const 0x1030) "fam6\00")   (data (i32.const 0x1040) "fam4\00")
  (data (i32.const 0x1050) "note6\00")  (data (i32.const 0x1060) "note4\00")
  (data (i32.const 0x1070) "agg6\00")   (data (i32.const 0x1080) "agg4\00")
  (data (i32.const 0x1090) "cnt6\00")   (data (i32.const 0x10a0) "cnt4\00")
  (data (i32.const 0x10b0) "jit6\00")   (data (i32.const 0x10c0) "jit4\00")
  (data (i32.const 0x10d0) "jm6\00")    (data (i32.const 0x10e0) "jm4\00")
  (data (i32.const 0x10f0) "iv\00")     (data (i32.const 0x1100) "ivs\00")
  (data (i32.const 0x1110) "ivj\00")    (data (i32.const 0x1120) "ivp\00")
  (data (i32.const 0x1130) "up\00")     (data (i32.const 0x1140) "count\00")
  (data (i32.const 0x1150) "pause\00")

  ;; ---------- texts (UTF-8; \c2\a0 is a no-break space) ----------
  (data (i32.const 0x1200) "IPv6\00")   (data (i32.const 0x1210) "IPv4\00")
  (data (i32.const 0x1220) "lane-v6\00") (data (i32.const 0x1230) "lane-v4\00")
  (data (i32.const 0x1240) "\e2\80\94\00")                         ;; —
  (data (i32.const 0x1250) "\c2\a0ms\00")
  (data (i32.const 0x1260) "\c2\a0MiB\00")
  (data (i32.const 0x1270) "\c2\a0KiB\00")
  (data (i32.const 0x1280) "\e2\80\a6\00")                         ;; …
  (data (i32.const 0x1290) "\e2\89\88\00")                         ;; ≈
  (data (i32.const 0x12a0) "Pause\00")
  (data (i32.const 0x12b0) "Resume\00")
  (data (i32.const 0x12c0) "timeout\00")
  (data (i32.const 0x12d0) "failed\00")
  (data (i32.const 0x12e0) "TIMEOUT\00")
  (data (i32.const 0x12f0) "ERR\00")
  (data (i32.const 0x1300) "<td>\00")
  (data (i32.const 0x1310) "</td>\00")
  (data (i32.const 0x1320) "<td class='\00")
  (data (i32.const 0x1340) "'>\00")
  (data (i32.const 0x1350) "pend\00")
  (data (i32.const 0x1360) "s-ok\00")
  (data (i32.const 0x1370) "s-to\00")
  (data (i32.const 0x1380) "s-err\00")
  (data (i32.const 0x1390) "<tr><td>\00")
  (data (i32.const 0x13a0) "</td></tr>\00")
  (data (i32.const 0x13c0) "response\00") (data (i32.const 0x13d0) "rtt\00")
  (data (i32.const 0x1400) "<a class='iplink' href='https://bgp.he.net/ip/\00")
  (data (i32.const 0x1440) "' target='_blank' rel='noopener noreferrer'>\00")
  (data (i32.const 0x1480) "</a>\00")
  (data (i32.const 0x1490) "IPv6 \e2\9c\93\00") (data (i32.const 0x14a0) "IPv4 \e2\9c\93\00")  ;; ✓
  (data (i32.const 0x14b0) "got IPv\00")
  (data (i32.const 0x14d0) "unexpected reply\00")
  (data (i32.const 0x1500) "<span class='badge ok'>\00")
  (data (i32.const 0x1520) "<span class='badge warn'>\00")
  (data (i32.const 0x1540) "<span class='badge bad'>\00")
  (data (i32.const 0x1560) "</span>\00")
  (data (i32.const 0x1580) "No IPv6 path: the dual-stack host was reached over IPv4.\00")
  (data (i32.const 0x15c0) "Your address changed \00")
  (data (i32.const 0x15e0) "\c3\97 since load.\00")              ;; ×
  (data (i32.const 0x1600) "<span>sent <b>\00")
  (data (i32.const 0x1610) "</b></span><span>ok <b>\00")
  (data (i32.const 0x1630) "</b></span><span>timeout <b>\00")
  (data (i32.const 0x1650) "</b></span><span>error <b>\00")
  (data (i32.const 0x1670) "</b></span><span>loss <b>\00")
  (data (i32.const 0x1690) "%</b></span><span>avg queue <b>\00")
  (data (i32.const 0x16b0) "</b></span><span class='brk'></span><span>\ce\a3 sent <b>\e2\89\88\00")
  (data (i32.const 0x16f0) "</b></span><span>\ce\a3 read <b>\00")
  (data (i32.const 0x1710) "</b></span>\00")
  (data (i32.const 0x1720) "min \00")
  (data (i32.const 0x1730) " \c2\b7 max \00")                    ;; ·
  (data (i32.const 0x1740) " \c2\b7 n \00")
  (data (i32.const 0x1750) "p95 \00")
  (data (i32.const 0x1760) " \c2\b7 p99.7 \00")
  (data (i32.const 0x1770) "mean |\ce\94RTT| \00")                ;; Δ
  (data (i32.const 0x1780) "uptime \00")
  (data (i32.const 0x1790) "h\c2\a0\00")
  (data (i32.const 0x17a0) "m\c2\a0\00")
  (data (i32.const 0x17b0) "s\00")
  (data (i32.const 0x17c0) "\c2\a0requests\00")
  (data (i32.const 0x17e0) "<span class='long'>\00")
  (data (i32.const 0x1800) "</td><td>\00")
  (data (i32.const 0x1810) "\c2\a0\00")
  (data (i32.const 0x1820) " \00")

  ;; ---------- the page ----------
  (data (i32.const 0x4000)
    "<style>"
    ":root{--accent:#2563eb;--border:#e5e7eb;--text:#111827;--text-2:#374151;--muted:#6b7280;--faint:#b0b6c0;"
    "--ok:#15803d;--warn:#b45309;--bad:#dc2626;--mono:ui-monospace,SFMono-Regular,Menlo,Consolas,'Liberation Mono',monospace}"
    "*{margin:0;padding:0;box-sizing:border-box}"
    "body{font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Ubuntu,sans-serif;background:#fff;color:var(--text);min-height:100vh;display:flex;flex-direction:column}"
    "header{display:flex;justify-content:space-between;align-items:center;gap:15px;flex-wrap:wrap;padding:20px;border-bottom:1px solid var(--border)}"
    ".brand{display:flex;flex-wrap:wrap;align-items:baseline;column-gap:8px;min-width:0}"
    "h1{font-size:2rem}.sub{font-size:.9rem;color:var(--muted)}.ver{font-family:var(--mono);font-size:.8rem}"
    ".acts{display:flex;align-items:center;gap:12px;margin-left:auto}.acts a{color:var(--accent);font-size:.9rem;text-decoration:none}"
    "button{background:var(--accent);color:#fff;border:0;border-radius:6px;padding:7px 14px;font-size:.9rem;font-weight:600;cursor:pointer}"
    "main{flex:1;width:100%;max-width:1200px;margin:0 auto;padding:20px;display:flex;flex-direction:column;gap:20px}"
    ".grid{display:grid;grid-template-columns:1.618fr 1fr;gap:20px}.grid.even{grid-template-columns:1fr 1fr}"
    "@media(max-width:800px){.grid,.grid.even{grid-template-columns:1fr}}"
    ".card{border:1px solid var(--border);border-radius:10px;padding:16px 18px;box-shadow:0 1px 3px rgba(0,0,0,.06);min-width:0}"
    ".card h2{font-size:.8rem;text-transform:uppercase;letter-spacing:.08em;color:var(--muted);font-weight:600;margin-bottom:10px;display:flex;justify-content:space-between;gap:10px;flex-wrap:wrap}"
    ".card h2 a{color:var(--accent);text-transform:none;letter-spacing:0;font-family:var(--mono);text-decoration:none}"
    ".myip{font-family:var(--mono);font-size:2.6rem;font-weight:700;overflow-wrap:anywhere;margin:4px 0 6px}.myip .long{font-size:1.6rem}"
    ".myip a{color:inherit;text-decoration:none}.note{font-size:.85rem;color:var(--text-2)}"
    ".badge{font-size:.75rem;padding:2px 8px;border-radius:10px;text-transform:none;letter-spacing:0}"
    ".badge.ok{background:#e7f6ec;color:var(--ok)}.badge.warn{background:#fdf0e6;color:var(--warn)}.badge.bad{background:#fdecec;color:var(--bad)}"
    ".metrics{display:grid;grid-template-columns:repeat(4,1fr);gap:12px}@media(max-width:800px){.metrics{grid-template-columns:1fr 1fr}}"
    ".label{font-size:.85rem;color:var(--muted)}.value{font-family:var(--mono);font-size:1.4rem;font-weight:700}.msub{font-family:var(--mono);font-size:.75rem;color:var(--muted)}"
    "table{border-collapse:collapse;font-family:var(--mono);font-size:.85rem;width:100%}"
    "th,td{padding:4px 8px;text-align:right;white-space:nowrap}th{color:var(--muted);font-weight:600;border-bottom:1px solid var(--border)}"
    "td:first-child,th:first-child{text-align:left}.scroll{overflow-x:auto}"
    ".cnt{display:flex;flex-wrap:wrap;gap:4px 14px;margin-top:10px;font-family:var(--mono);font-size:.85rem;color:var(--text-2)}.cnt .brk{flex-basis:100%;height:0}"
    ".lane-v6{color:#7c3aed}.lane-v4{color:#1d4ed8}.s-ok{color:var(--ok)}.s-to{color:var(--bad)}.s-err{color:var(--warn)}.pend{color:var(--muted)}"
    "td a.iplink{color:inherit;text-decoration:none}"
    "footer{text-align:center;padding:18px;font-size:.8rem;color:var(--muted)}footer a{color:var(--muted)}"
    "</style>"
    "<header><div class='brand'><h1>Kuki.Schmuki.Tisipuki://</h1><span class='sub'>@NoSocial.Net</span>"
    "<span class='sub ver'>WebAssembly v1.22.0</span></div>"
    "<div class='acts'><a href='../'>JavaScript version</a><button id='pause' data-act='1'>Pause</button></div></header>"
    "<main>"
    "<div class='grid'>"
    "<section class='card'><h2><span>IPv6 \c2\b7 <a href='https://checkip.global.api.aws/' target='_blank' rel='noopener noreferrer'>https://checkip.global.api.aws/</a></span><span id='fam6'></span></h2>"
    "<div class='myip' id='ip6'>\e2\80\a6</div><div class='note' id='note6'></div></section>"
    "<section class='card'><h2><span>IPv4 \c2\b7 <a href='https://checkip.amazonaws.com/' target='_blank' rel='noopener noreferrer'>https://checkip.amazonaws.com/</a></span><span id='fam4'></span></h2>"
    "<div class='myip' id='ip4'>\e2\80\a6</div><div class='note' id='note4'></div></section>"
    "</div>"
    "<section class='card'><h2><span>Timing</span><span id='up'></span></h2><div class='metrics'>"
    "<div><div class='label'>Send interval (target 1000\c2\a0ms)</div><div class='value' id='iv'></div><div class='msub' id='ivs'></div></div>"
    "<div><div class='label'>Send jitter (\cf\83 of interval)</div><div class='value' id='ivj'></div><div class='msub' id='ivp'></div></div>"
    "<div><div class='label'>IPv6 RTT jitter (RFC 3550)</div><div class='value' id='jit6'></div><div class='msub' id='jm6'></div></div>"
    "<div><div class='label'>IPv4 RTT jitter (RFC 3550)</div><div class='value' id='jit4'></div><div class='msub' id='jm4'></div></div>"
    "</div></section>"
    "<div class='grid even'>"
    "<section class='card'><h2><span>IPv6 aggregates, ms</span></h2><div class='scroll'><table><thead><tr><th>phase</th><th>n</th><th>avg</th><th>stddev</th>"
    "<th>1\cf\83 p68</th><th>2\cf\83 p95</th><th>3\cf\83 p99.7</th><th>min</th><th>max</th></tr></thead><tbody id='agg6'></tbody></table></div><div class='cnt' id='cnt6'></div></section>"
    "<section class='card'><h2><span>IPv4 aggregates, ms</span></h2><div class='scroll'><table><thead><tr><th>phase</th><th>n</th><th>avg</th><th>stddev</th>"
    "<th>1\cf\83 p68</th><th>2\cf\83 p95</th><th>3\cf\83 p99.7</th><th>min</th><th>max</th></tr></thead><tbody id='agg4'></tbody></table></div><div class='cnt' id='cnt4'></div></section>"
    "</div>"
    "<section class='card'><h2><span>Log (newest first)</span><span id='count'></span></h2><div class='scroll'><table>"
    "<thead><tr><th>sent at (UTC)</th><th>lane</th><th>#</th><th>your ip</th><th>http</th><th>response ms</th><th>rtt ms</th>"
    "<th>sent B</th><th>read B</th><th>\ce\a3 sent KiB</th><th>\ce\a3 read KiB</th><th>queue</th></tr></thead><tbody id='logb'></tbody></table></div></section>"
    "</main>"
    "<footer>Kuki.Schmuki.Tisipuki:// in WebAssembly: one hand-written <a href='kuki.wat'>kuki.wat</a>, assembled by the "
    "<a href='https://github.com/WebAssembly/spec' target='_blank' rel='noopener noreferrer'>WebAssembly reference interpreter</a> "
    "\c2\b7 <a href='../'>JavaScript version</a> \c2\b7 <a href='https://nosocial.net' target='_blank' rel='noopener'>@NoSocial.Net</a></footer>"
    "\00")

  ;; ---------- output ----------
  (func $c (param $b i32)
    (i32.store8 (global.get $op) (local.get $b))
    (global.set $op (i32.add (global.get $op) (i32.const 1))))

  ;; a NUL-terminated string
  (func $s (param $p i32) (local $b i32)
    (block $done
      (loop $next
        (local.set $b (i32.load8_u (local.get $p)))
        (br_if $done (i32.eqz (local.get $b)))
        (call $c (local.get $b))
        (local.set $p (i32.add (local.get $p) (i32.const 1)))
        (br $next))))

  ;; n bytes from p
  (func $copy (param $p i32) (param $n i32)
    (memory.copy (global.get $op) (local.get $p) (local.get $n))
    (global.set $op (i32.add (global.get $op) (local.get $n))))

  ;; an unsigned integer in decimal
  (func $u (param $v i64) (local $p i32)
    (local.set $p (i32.const 0x0fa0))
    (loop $digit
      (local.set $p (i32.sub (local.get $p) (i32.const 1)))
      (i32.store8 (local.get $p) (i32.add (i32.const 48) (i32.wrap_i64 (i64.rem_u (local.get $v) (i64.const 10)))))
      (local.set $v (i64.div_u (local.get $v) (i64.const 10)))
      (br_if $digit (i64.ne (local.get $v) (i64.const 0))))
    (call $copy (local.get $p) (i32.sub (i32.const 0x0fa0) (local.get $p))))

  ;; the same, zero-padded to w digits
  (func $upad (param $v i64) (param $w i32) (local $t i64) (local $d i32)
    (local.set $t (local.get $v))
    (local.set $d (i32.const 1))
    (block $done
      (loop $count
        (br_if $done (i64.lt_u (local.get $t) (i64.const 10)))
        (local.set $t (i64.div_u (local.get $t) (i64.const 10)))
        (local.set $d (i32.add (local.get $d) (i32.const 1)))
        (br $count)))
    (block $done
      (loop $pad
        (br_if $done (i32.ge_s (local.get $d) (local.get $w)))
        (call $c (i32.const 48))
        (local.set $d (i32.add (local.get $d) (i32.const 1)))
        (br $pad)))
    (call $u (local.get $v)))

  (func $ui (param $v i32) (call $u (i64.extend_i32_u (local.get $v))))

  ;; a number with dec decimals, like toFixed; NaN (no data) is a dash
  (func $fx (param $x f64) (param $dec i32) (local $sc f64) (local $si i64) (local $v i64) (local $i i32)
    (if (f64.ne (local.get $x) (local.get $x)) (then (call $s (i32.const 0x1240)) (return)))
    (if (f64.lt (local.get $x) (f64.const 0))
      (then (call $c (i32.const 45)) (local.set $x (f64.neg (local.get $x)))))
    (local.set $sc (f64.const 1))
    (local.set $si (i64.const 1))
    (block $done
      (loop $pow
        (br_if $done (i32.ge_s (local.get $i) (local.get $dec)))
        (local.set $sc (f64.mul (local.get $sc) (f64.const 10)))
        (local.set $si (i64.mul (local.get $si) (i64.const 10)))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $pow)))
    (local.set $v (i64.trunc_f64_u (f64.nearest (f64.mul (local.get $x) (local.get $sc)))))
    (call $u (i64.div_u (local.get $v) (local.get $si)))
    (if (local.get $dec)
      (then
        (call $c (i32.const 46))
        (call $upad (i64.rem_u (local.get $v) (local.get $si)) (local.get $dec)))))

  ;; milliseconds with " ms", or a dash
  (func $ms (param $x f64) (param $dec i32)
    (call $fx (local.get $x) (local.get $dec))
    (if (f64.eq (local.get $x) (local.get $x)) (then (call $s (i32.const 0x1250)))))

  ;; a byte count: as is below 10 KiB, then KiB, then MiB
  (func $bytes (param $n f64)
    (if (f64.ge (local.get $n) (f64.const 1048576))
      (then (call $fx (f64.div (local.get $n) (f64.const 1048576)) (i32.const 2)) (call $s (i32.const 0x1260)) (return)))
    (if (f64.ge (local.get $n) (f64.const 10240))
      (then (call $fx (f64.div (local.get $n) (f64.const 1024)) (i32.const 1)) (call $s (i32.const 0x1270)) (return)))
    (call $u (i64.trunc_f64_u (local.get $n))))

  ;; a time as ISO 8601 in UTC, 2026-12-11T14:46:50.164Z (days to a date: Howard Hinnant's civil_from_days)
  (func $iso (param $ms f64)
    (local $t i64) (local $days i64) (local $rem i64) (local $z i64) (local $era i64) (local $doe i64)
    (local $yoe i64) (local $y i64) (local $doy i64) (local $mp i64) (local $d i64) (local $m i64)
    (local.set $t (i64.trunc_f64_s (local.get $ms)))
    (local.set $days (i64.div_u (local.get $t) (i64.const 86400000)))
    (local.set $rem (i64.rem_u (local.get $t) (i64.const 86400000)))
    (local.set $z (i64.add (local.get $days) (i64.const 719468)))
    (local.set $era (i64.div_u (local.get $z) (i64.const 146097)))
    (local.set $doe (i64.sub (local.get $z) (i64.mul (local.get $era) (i64.const 146097))))
    (local.set $yoe (i64.div_u
      (i64.sub (i64.add (i64.sub (local.get $doe) (i64.div_u (local.get $doe) (i64.const 1460)))
                        (i64.div_u (local.get $doe) (i64.const 36524)))
               (i64.div_u (local.get $doe) (i64.const 146096)))
      (i64.const 365)))
    (local.set $y (i64.add (local.get $yoe) (i64.mul (local.get $era) (i64.const 400))))
    (local.set $doy (i64.sub (local.get $doe)
      (i64.sub (i64.add (i64.mul (i64.const 365) (local.get $yoe)) (i64.div_u (local.get $yoe) (i64.const 4)))
               (i64.div_u (local.get $yoe) (i64.const 100)))))
    (local.set $mp (i64.div_u (i64.add (i64.mul (i64.const 5) (local.get $doy)) (i64.const 2)) (i64.const 153)))
    (local.set $d (i64.add (i64.sub (local.get $doy)
      (i64.div_u (i64.add (i64.mul (i64.const 153) (local.get $mp)) (i64.const 2)) (i64.const 5))) (i64.const 1)))
    (local.set $m (select (i64.add (local.get $mp) (i64.const 3)) (i64.sub (local.get $mp) (i64.const 9))
                          (i64.lt_u (local.get $mp) (i64.const 10))))
    (if (i64.le_u (local.get $m) (i64.const 2)) (then (local.set $y (i64.add (local.get $y) (i64.const 1)))))
    (call $upad (local.get $y) (i32.const 4)) (call $c (i32.const 45))
    (call $upad (local.get $m) (i32.const 2)) (call $c (i32.const 45))
    (call $upad (local.get $d) (i32.const 2)) (call $c (i32.const 84))
    (call $upad (i64.div_u (local.get $rem) (i64.const 3600000)) (i32.const 2)) (call $c (i32.const 58))
    (call $upad (i64.rem_u (i64.div_u (local.get $rem) (i64.const 60000)) (i64.const 60)) (i32.const 2)) (call $c (i32.const 58))
    (call $upad (i64.rem_u (i64.div_u (local.get $rem) (i64.const 1000)) (i64.const 60)) (i32.const 2)) (call $c (i32.const 46))
    (call $upad (i64.rem_u (local.get $rem) (i64.const 1000)) (i32.const 3)) (call $c (i32.const 90)))

  ;; send what was written to the page: as the content of the element with this id
  (func $flush (param $id i32)
    (call $html (local.get $id) (i32.const 0x10000) (i32.sub (global.get $op) (i32.const 0x10000)))
    (global.set $op (i32.const 0x10000)))

  ;; "r<lane>-<seq>", the id of a log row
  (func $rowid (param $L i32) (param $seq i32) (result i32) (local $keep i32)
    (local.set $keep (global.get $op))
    (global.set $op (i32.const 0x0180))
    (call $c (i32.const 114)) (call $ui (local.get $L)) (call $c (i32.const 45)) (call $ui (local.get $seq)) (call $c (i32.const 0))
    (global.set $op (local.get $keep))
    (i32.const 0x0180))

  (func $td (call $s (i32.const 0x1300)))
  (func $tde (call $s (i32.const 0x1310)))
  (func $tdc (param $cls i32) (call $s (i32.const 0x1320)) (call $s (local.get $cls)) (call $s (i32.const 0x1340)))

  ;; ---------- lanes ----------
  (func $la (param $L i32) (result i32) (i32.add (i32.const 0x0800) (i32.shl (local.get $L) (i32.const 7))))
  (func $inc (param $a i32) (i32.store (local.get $a) (i32.add (i32.load (local.get $a)) (i32.const 1))))

  ;; ---------- the average queue: requests in flight (L, the number in system), averaged over time ----------
  ;; 0x0900 + 32·L: area under the queue (f64), time counted (f64), last change (f64). Paused time with
  ;; nothing in flight is not counted, so a pause does not dilute the average.
  (func $qa (param $L i32) (result i32) (i32.add (i32.const 0x0900) (i32.shl (local.get $L) (i32.const 5))))
  (func $qtouch (param $L i32) (local $q i32) (local $t f64) (local $dt f64) (local $n i32)
    (local.set $q (call $qa (local.get $L)))
    (local.set $t (call $now))
    (local.set $dt (f64.sub (local.get $t) (f64.load offset=16 (local.get $q))))
    (local.set $n (i32.load offset=4 (call $la (local.get $L))))
    (f64.store (local.get $q) (f64.add (f64.load (local.get $q)) (f64.mul (f64.convert_i32_u (local.get $n)) (local.get $dt))))
    (if (i32.or (i32.eqz (global.get $paused)) (local.get $n))
      (then (f64.store offset=8 (local.get $q) (f64.add (f64.load offset=8 (local.get $q)) (local.get $dt)))))
    (f64.store offset=16 (local.get $q) (local.get $t)))
  (func $avgq (param $L i32) (result f64) (local $q i32)
    (call $qtouch (local.get $L))
    (local.set $q (call $qa (local.get $L)))
    (if (result f64) (f64.gt (f64.load offset=8 (local.get $q)) (f64.const 0))
      (then (f64.div (f64.load (local.get $q)) (f64.load offset=8 (local.get $q))))
      (else (call $nan))))

  ;; ---------- series: samples kept sorted, with a running mean and sum of squares ----------
  (func $sm (param $k i32) (result i32) (i32.add (i32.const 0x0a00) (i32.shl (local.get $k) (i32.const 5))))
  (func $sd (param $k i32) (result i32) (i32.add (i32.const 0x100000) (i32.shl (local.get $k) (i32.const 20))))
  (func $sn (param $k i32) (result i32) (i32.load (call $sm (local.get $k))))

  (func $add (param $k i32) (param $v f64)
    (local $m i32) (local $base i32) (local $n i32) (local $lo i32) (local $hi i32) (local $mid i32) (local $delta f64) (local $mean f64)
    (local.set $m (call $sm (local.get $k)))
    (local.set $base (call $sd (local.get $k)))
    (local.set $n (i32.load (local.get $m)))
    (if (i32.ge_u (local.get $n) (i32.const 131072)) (then (return)))   ;; full: 36 hours of samples
    (local.set $hi (local.get $n))
    (block $found
      (loop $search
        (br_if $found (i32.ge_u (local.get $lo) (local.get $hi)))
        (local.set $mid (i32.shr_u (i32.add (local.get $lo) (local.get $hi)) (i32.const 1)))
        (if (f64.le (f64.load (i32.add (local.get $base) (i32.shl (local.get $mid) (i32.const 3)))) (local.get $v))
          (then (local.set $lo (i32.add (local.get $mid) (i32.const 1))))
          (else (local.set $hi (local.get $mid))))
        (br $search)))
    (memory.copy
      (i32.add (local.get $base) (i32.shl (i32.add (local.get $lo) (i32.const 1)) (i32.const 3)))
      (i32.add (local.get $base) (i32.shl (local.get $lo) (i32.const 3)))
      (i32.shl (i32.sub (local.get $n) (local.get $lo)) (i32.const 3)))
    (f64.store (i32.add (local.get $base) (i32.shl (local.get $lo) (i32.const 3))) (local.get $v))
    (local.set $n (i32.add (local.get $n) (i32.const 1)))
    (i32.store (local.get $m) (local.get $n))
    (local.set $mean (f64.load offset=8 (local.get $m)))
    (local.set $delta (f64.sub (local.get $v) (local.get $mean)))
    (local.set $mean (f64.add (local.get $mean) (f64.div (local.get $delta) (f64.convert_i32_u (local.get $n)))))
    (f64.store offset=8 (local.get $m) (local.get $mean))
    (f64.store offset=16 (local.get $m)
      (f64.add (f64.load offset=16 (local.get $m)) (f64.mul (local.get $delta) (f64.sub (local.get $v) (local.get $mean))))))

  (func $nan (result f64) (f64.div (f64.const 0) (f64.const 0)))
  (func $at (param $k i32) (param $i i32) (result f64)
    (f64.load (i32.add (call $sd (local.get $k)) (i32.shl (local.get $i) (i32.const 3)))))
  (func $avg (param $k i32) (result f64)
    (if (result f64) (call $sn (local.get $k)) (then (f64.load offset=8 (call $sm (local.get $k)))) (else (call $nan))))
  (func $std (param $k i32) (result f64) (local $n i32)
    (local.set $n (call $sn (local.get $k)))
    (if (i32.eqz (local.get $n)) (then (return (call $nan))))
    (if (i32.eq (local.get $n) (i32.const 1)) (then (return (f64.const 0))))
    (f64.sqrt (f64.div (f64.load offset=16 (call $sm (local.get $k))) (f64.convert_i32_u (i32.sub (local.get $n) (i32.const 1))))))
  (func $min (param $k i32) (result f64)
    (if (result f64) (call $sn (local.get $k)) (then (call $at (local.get $k) (i32.const 0))) (else (call $nan))))
  (func $max (param $k i32) (result f64)
    (if (result f64) (call $sn (local.get $k))
      (then (call $at (local.get $k) (i32.sub (call $sn (local.get $k)) (i32.const 1)))) (else (call $nan))))
  ;; percentile p (0-100), interpolated between the two nearest ranks
  (func $pct (param $k i32) (param $p f64) (result f64) (local $n i32) (local $rank f64) (local $lo i32) (local $hi i32) (local $a f64)
    (local.set $n (call $sn (local.get $k)))
    (if (i32.eqz (local.get $n)) (then (return (call $nan))))
    (local.set $rank (f64.mul (f64.div (local.get $p) (f64.const 100)) (f64.convert_i32_u (i32.sub (local.get $n) (i32.const 1)))))
    (local.set $lo (i32.trunc_f64_u (f64.floor (local.get $rank))))
    (local.set $hi (i32.trunc_f64_u (f64.ceil (local.get $rank))))
    (local.set $a (call $at (local.get $k) (local.get $lo)))
    (f64.add (local.get $a)
      (f64.mul (f64.sub (call $at (local.get $k) (local.get $hi)) (local.get $a))
               (f64.sub (local.get $rank) (f64.convert_i32_u (local.get $lo))))))

  ;; ---------- the page parts ----------
  ;; an address, as a link to its page on bgp.he.net
  (func $iplink (param $p i32) (param $n i32)
    (call $s (i32.const 0x1400)) (call $copy (local.get $p) (local.get $n))
    (call $s (i32.const 0x1440)) (call $copy (local.get $p) (local.get $n)) (call $s (i32.const 0x1480)))

  ;; 4 for an IPv4 address, 6 for IPv6, 0 for anything else
  (func $family (param $p i32) (param $n i32) (result i32) (local $i i32) (local $b i32) (local $colon i32) (local $other i32)
    (block $done
      (loop $next
        (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
        (local.set $b (i32.load8_u (i32.add (local.get $p) (local.get $i))))
        (if (i32.eq (local.get $b) (i32.const 58)) (then (local.set $colon (i32.const 1))))
        (if (i32.and (i32.ne (local.get $b) (i32.const 46)) (i32.or (i32.lt_u (local.get $b) (i32.const 48)) (i32.gt_u (local.get $b) (i32.const 57))))
          (then (local.set $other (i32.const 1))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $next)))
    (if (i32.eqz (local.get $n)) (then (return (i32.const 0))))
    (if (local.get $colon) (then (return (i32.const 6))))
    (if (i32.eqz (local.get $other)) (then (return (i32.const 4))))
    (i32.const 0))

  ;; only hex digits, dots and colons: safe to put into the page as it is
  (func $addrlike (param $p i32) (param $n i32) (result i32) (local $i i32) (local $b i32)
    (if (i32.or (i32.eqz (local.get $n)) (i32.gt_u (local.get $n) (i32.const 45))) (then (return (i32.const 0))))
    (block $done
      (loop $next
        (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
        (local.set $b (i32.or (i32.load8_u (i32.add (local.get $p) (local.get $i))) (i32.const 32)))  ;; lower case
        (if (i32.eqz (i32.or (i32.or (i32.and (i32.ge_u (local.get $b) (i32.const 48)) (i32.le_u (local.get $b) (i32.const 58)))
                                     (i32.and (i32.ge_u (local.get $b) (i32.const 97)) (i32.le_u (local.get $b) (i32.const 102))))
                             (i32.eq (local.get $b) (i32.const 46))))
          (then (return (i32.const 0))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $next)))
    (i32.const 1))

  ;; the lane's card: the address, whether it came over the expected family, and notes
  (func $card (param $L i32) (local $a i32) (local $ip i32) (local $n i32) (local $fam i32) (local $want i32)
    (local.set $a (call $la (local.get $L)))
    (local.set $ip (i32.add (local.get $a) (i32.const 80)))
    (local.set $n (i32.load offset=28 (local.get $a)))
    (if (i32.gt_u (local.get $n) (i32.const 15)) (then (call $s (i32.const 0x17e0))))
    (call $iplink (local.get $ip) (local.get $n))
    (if (i32.gt_u (local.get $n) (i32.const 15)) (then (call $s (i32.const 0x1560))))
    (call $flush (i32.add (i32.const 0x1010) (i32.shl (local.get $L) (i32.const 4))))
    (local.set $fam (call $family (local.get $ip) (local.get $n)))
    (local.set $want (select (i32.const 6) (i32.const 4) (i32.eqz (local.get $L))))
    (if (i32.eq (local.get $fam) (local.get $want))
      (then (call $s (i32.const 0x1500)) (call $s (i32.add (i32.const 0x1490) (i32.shl (local.get $L) (i32.const 4)))))
      (else
        (if (local.get $fam)
          (then (call $s (i32.const 0x1520)) (call $s (i32.const 0x14b0)) (call $ui (local.get $fam)))
          (else (call $s (i32.const 0x1540)) (call $s (i32.const 0x14d0))))))
    (call $s (i32.const 0x1560))
    (call $flush (i32.add (i32.const 0x1030) (i32.shl (local.get $L) (i32.const 4))))
    (if (i32.and (i32.eqz (local.get $L)) (i32.eq (local.get $fam) (i32.const 4)))
      (then (call $s (i32.const 0x1580))))
    (if (i32.load offset=24 (local.get $a))
      (then
        (if (i32.ne (global.get $op) (i32.const 0x10000)) (then (call $s (i32.const 0x1820))))
        (call $s (i32.const 0x15c0)) (call $ui (i32.load offset=24 (local.get $a))) (call $s (i32.const 0x15e0))))
    (call $flush (i32.add (i32.const 0x1050) (i32.shl (local.get $L) (i32.const 4)))))

  ;; one row of an aggregates table
  (func $aggrow (param $phase i32) (param $k i32)
    (call $s (i32.const 0x1390)) (call $s (local.get $phase))
    (call $s (i32.const 0x1800)) (call $ui (call $sn (local.get $k)))
    (call $s (i32.const 0x1800)) (call $fx (call $avg (local.get $k)) (i32.const 1))
    (call $s (i32.const 0x1800)) (call $fx (call $std (local.get $k)) (i32.const 1))
    (call $s (i32.const 0x1800)) (call $fx (call $pct (local.get $k) (f64.const 68.27)) (i32.const 1))
    (call $s (i32.const 0x1800)) (call $fx (call $pct (local.get $k) (f64.const 95.45)) (i32.const 1))
    (call $s (i32.const 0x1800)) (call $fx (call $pct (local.get $k) (f64.const 99.73)) (i32.const 1))
    (call $s (i32.const 0x1800)) (call $fx (call $min (local.get $k)) (i32.const 1))
    (call $s (i32.const 0x1800)) (call $fx (call $max (local.get $k)) (i32.const 1))
    (call $s (i32.const 0x13a0)))

  ;; the lane's aggregates and counters
  (func $agg (param $L i32) (local $a i32) (local $done i32) (local $loss f64)
    (local.set $a (call $la (local.get $L)))
    (call $aggrow (i32.const 0x13c0) (i32.shl (local.get $L) (i32.const 1)))
    (call $aggrow (i32.const 0x13d0) (i32.add (i32.shl (local.get $L) (i32.const 1)) (i32.const 1)))
    (call $flush (i32.add (i32.const 0x1070) (i32.shl (local.get $L) (i32.const 4))))
    (local.set $done (i32.load offset=20 (local.get $a)))
    (if (local.get $done)
      (then (local.set $loss (f64.div (f64.mul (f64.convert_i32_u (i32.add (i32.load offset=12 (local.get $a)) (i32.load offset=16 (local.get $a))))
                                               (f64.const 100))
                                      (f64.convert_i32_u (local.get $done))))))
    (call $s (i32.const 0x1600)) (call $ui (i32.load (local.get $a)))
    (call $s (i32.const 0x1610)) (call $ui (i32.load offset=8 (local.get $a)))
    (call $s (i32.const 0x1630)) (call $ui (i32.load offset=12 (local.get $a)))
    (call $s (i32.const 0x1650)) (call $ui (i32.load offset=16 (local.get $a)))
    (call $s (i32.const 0x1670)) (call $fx (local.get $loss) (i32.const 2))
    (call $s (i32.const 0x1690)) (call $fx (call $avgq (local.get $L)) (i32.const 3))
    (call $s (i32.const 0x16b0)) (call $bytes (f64.load offset=32 (local.get $a)))
    (call $s (i32.const 0x16f0)) (call $bytes (f64.load offset=40 (local.get $a)))
    (call $s (i32.const 0x1710))
    (call $flush (i32.add (i32.const 0x1090) (i32.shl (local.get $L) (i32.const 4)))))

  ;; the timing card: send interval and its jitter, each lane's RTT jitter
  (func $timing (local $L i32) (local $a i32) (local $n i32)
    (call $ms (call $avg (i32.const 4)) (i32.const 1)) (call $flush (i32.const 0x10f0))
    (if (call $sn (i32.const 4))
      (then
        (call $s (i32.const 0x1720)) (call $fx (call $min (i32.const 4)) (i32.const 1))
        (call $s (i32.const 0x1730)) (call $fx (call $max (i32.const 4)) (i32.const 1))
        (call $s (i32.const 0x1740)) (call $ui (call $sn (i32.const 4)))))
    (call $flush (i32.const 0x1100))
    (call $ms (call $std (i32.const 4)) (i32.const 2)) (call $flush (i32.const 0x1110))
    (if (call $sn (i32.const 4))
      (then
        (call $s (i32.const 0x1750)) (call $fx (call $pct (i32.const 4) (f64.const 95.45)) (i32.const 1))
        (call $s (i32.const 0x1760)) (call $fx (call $pct (i32.const 4) (f64.const 99.73)) (i32.const 1))))
    (call $flush (i32.const 0x1120))
    (loop $lane
      (local.set $a (call $la (local.get $L)))
      (if (f64.lt (f64.load offset=48 (local.get $a)) (f64.const 0))
        (then (call $s (i32.const 0x1240)))
        (else (call $ms (f64.load offset=48 (local.get $a)) (i32.const 2))))
      (call $flush (i32.add (i32.const 0x10b0) (i32.shl (local.get $L) (i32.const 4))))
      (local.set $n (i32.load offset=72 (local.get $a)))
      (if (local.get $n)
        (then (call $s (i32.const 0x1770))
              (call $ms (f64.div (f64.load offset=64 (local.get $a)) (f64.convert_i32_u (local.get $n))) (i32.const 2)))
        (else (call $s (i32.const 0x1810))))
      (call $flush (i32.add (i32.const 0x10d0) (i32.shl (local.get $L) (i32.const 4))))
      (local.set $L (i32.add (local.get $L) (i32.const 1)))
      (br_if $lane (i32.lt_u (local.get $L) (i32.const 2))))
    (call $ui (global.get $total)) (call $s (i32.const 0x17c0)) (call $flush (i32.const 0x1140)))

  (func $uptime (local $sec i64)
    (local.set $sec (i64.trunc_f64_u (f64.div (f64.sub (call $now) (global.get $started)) (f64.const 1000))))
    (call $s (i32.const 0x1780))
    (call $u (i64.div_u (local.get $sec) (i64.const 3600))) (call $s (i32.const 0x1790))
    (call $upad (i64.rem_u (i64.div_u (local.get $sec) (i64.const 60)) (i64.const 60)) (i32.const 2)) (call $s (i32.const 0x17a0))
    (call $upad (i64.rem_u (local.get $sec) (i64.const 60)) (i32.const 2)) (call $s (i32.const 0x17b0))
    (call $flush (i32.const 0x1130)))

  ;; the start of a log row: when, which lane, which request
  (func $rowhead (param $L i32) (param $seq i32)
    (call $td)
    (call $iso (f64.load (i32.add (i32.const 0x0c00)
      (i32.shl (i32.add (i32.shl (local.get $L) (i32.const 6)) (i32.and (local.get $seq) (i32.const 63))) (i32.const 3)))))
    (call $tde)
    (call $tdc (i32.add (i32.const 0x1220) (i32.shl (local.get $L) (i32.const 4))))
    (call $s (i32.add (i32.const 0x1200) (i32.shl (local.get $L) (i32.const 4)))) (call $tde)
    (call $td) (call $ui (local.get $seq)) (call $tde))

  ;; ---------- one request ----------
  (func $send (param $L i32) (local $a i32) (local $seq i32) (local $i i32)
    (local.set $a (call $la (local.get $L)))
    (local.set $seq (i32.add (i32.load (local.get $a)) (i32.const 1)))
    (i32.store (local.get $a) (local.get $seq))
    (call $qtouch (local.get $L))
    (call $inc (i32.add (local.get $a) (i32.const 4)))
    (global.set $total (i32.add (global.get $total) (i32.const 1)))
    (f64.store (i32.add (i32.const 0x0c00)
      (i32.shl (i32.add (i32.shl (local.get $L) (i32.const 6)) (i32.and (local.get $seq) (i32.const 63))) (i32.const 3)))
      (call $epoch))
    (call $rowhead (local.get $L) (local.get $seq))
    (call $tdc (i32.const 0x1350)) (call $s (i32.const 0x1280)) (call $tde)
    (loop $cell
      (call $td) (call $tde)
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $cell (i32.lt_u (local.get $i) (i32.const 8))))
    (call $row (call $rowid (local.get $L) (local.get $seq)) (i32.const 0x10000) (i32.sub (global.get $op) (i32.const 0x10000)))
    (global.set $op (i32.const 0x10000))
    (call $probe (local.get $L) (local.get $seq)))

  ;; The host's answer to request seq of lane L. outcome: 0 fine, 1 timed out, 2 failed (status 0: no answer
  ;; at all; else the HTTP status). resp and rtt in ms, -1 if not reached. The body's first bytes are in inbuf.
  (func (export "result")
    (param $L i32) (param $seq i32) (param $status i32) (param $outcome i32)
    (param $resp f64) (param $rtt f64) (param $sent i32) (param $read i32) (param $blen i32)
    (local $a i32) (local $p i32) (local $n i32) (local $d f64) (local $j f64) (local $valid i32) (local $ip i32)
    (local.set $a (call $la (local.get $L)))
    (call $qtouch (local.get $L))
    (i32.store offset=4 (local.get $a) (i32.sub (i32.load offset=4 (local.get $a)) (i32.const 1)))
    (call $inc (i32.add (local.get $a) (i32.const 20)))
    (call $inc (i32.add (local.get $a) (select (i32.const 8) (select (i32.const 12) (i32.const 16) (i32.eq (local.get $outcome) (i32.const 1)))
                                               (i32.eqz (local.get $outcome)))))
    ;; timed-out or failed requests count at the timeout latency for what they did not finish
    (if (local.get $outcome)
      (then
        (if (f64.lt (local.get $resp) (f64.const 0)) (then (local.set $resp (f64.const 4000))))
        (if (i32.or (f64.lt (local.get $rtt) (f64.const 0)) (i32.eq (local.get $outcome) (i32.const 1)))
          (then (local.set $rtt (f64.const 4000))))))
    (f64.store offset=32 (local.get $a) (f64.add (f64.load offset=32 (local.get $a)) (f64.convert_i32_u (local.get $sent))))
    (f64.store offset=40 (local.get $a) (f64.add (f64.load offset=40 (local.get $a)) (f64.convert_i32_u (local.get $read))))
    (call $add (i32.shl (local.get $L) (i32.const 1)) (local.get $resp))
    (call $add (i32.add (i32.shl (local.get $L) (i32.const 1)) (i32.const 1)) (local.get $rtt))
    ;; RFC 3550 interarrival jitter on RTT
    (if (f64.ge (f64.load offset=56 (local.get $a)) (f64.const 0))
      (then
        (local.set $d (f64.abs (f64.sub (local.get $rtt) (f64.load offset=56 (local.get $a)))))
        (local.set $j (f64.max (f64.load offset=48 (local.get $a)) (f64.const 0)))
        (f64.store offset=48 (local.get $a) (f64.add (local.get $j) (f64.div (f64.sub (local.get $d) (local.get $j)) (f64.const 16))))
        (f64.store offset=64 (local.get $a) (f64.add (f64.load offset=64 (local.get $a)) (local.get $d)))
        (call $inc (i32.add (local.get $a) (i32.const 72)))))
    (f64.store offset=56 (local.get $a) (local.get $rtt))
    ;; the body, trimmed: the address
    (local.set $p (global.get $inbuf))
    (local.set $n (local.get $blen))
    (block $done
      (loop $lead
        (br_if $done (i32.eqz (local.get $n)))
        (br_if $done (i32.gt_u (i32.load8_u (local.get $p)) (i32.const 32)))
        (local.set $p (i32.add (local.get $p) (i32.const 1)))
        (local.set $n (i32.sub (local.get $n) (i32.const 1)))
        (br $lead)))
    (block $done
      (loop $trail
        (br_if $done (i32.eqz (local.get $n)))
        (br_if $done (i32.gt_u (i32.load8_u (i32.sub (i32.add (local.get $p) (local.get $n)) (i32.const 1))) (i32.const 32)))
        (local.set $n (i32.sub (local.get $n) (i32.const 1)))
        (br $trail)))
    (local.set $valid (call $addrlike (local.get $p) (local.get $n)))
    (local.set $ip (i32.add (local.get $a) (i32.const 80)))
    (if (i32.and (i32.eqz (local.get $outcome)) (local.get $valid))
      (then
        (if (i32.load offset=28 (local.get $a))
          (then
            (if (i32.or (i32.ne (i32.load offset=28 (local.get $a)) (local.get $n))
                        (i32.ne (call $same (local.get $ip) (local.get $p) (local.get $n)) (i32.const 1)))
              (then (call $inc (i32.add (local.get $a) (i32.const 24)))))))
        (memory.copy (local.get $ip) (local.get $p) (local.get $n))
        (i32.store offset=28 (local.get $a) (local.get $n))
        (call $card (local.get $L))))
    ;; the log row, filled in
    (call $rowhead (local.get $L) (local.get $seq))
    (if (i32.and (i32.eqz (local.get $outcome)) (local.get $valid))
      (then (call $td) (call $iplink (local.get $p) (local.get $n)) (call $tde))
      (else
        (call $tdc (i32.const 0x1350))
        (if (i32.eq (local.get $outcome) (i32.const 1))
          (then (call $s (i32.const 0x12c0)))
          (else (if (i32.eqz (local.get $status))
            (then (call $s (i32.const 0x12d0)))
            (else (if (local.get $valid) (then (call $copy (local.get $p) (local.get $n))))))))
        (call $tde)))
    (if (i32.eq (local.get $outcome) (i32.const 1))
      (then (call $tdc (i32.const 0x1370)) (call $s (i32.const 0x12e0)))
      (else (if (i32.eqz (local.get $status))
        (then (call $tdc (i32.const 0x1380)) (call $s (i32.const 0x12f0)))
        (else (call $tdc (select (i32.const 0x1360) (i32.const 0x1380) (i32.eqz (local.get $outcome)))) (call $ui (local.get $status))))))
    (call $tde)
    (call $td) (call $fx (local.get $resp) (i32.const 1)) (call $tde)
    (call $td) (call $fx (local.get $rtt) (i32.const 1)) (call $tde)
    (call $td) (call $s (i32.const 0x1290)) (call $ui (local.get $sent)) (call $tde)
    (call $td) (call $ui (local.get $read)) (call $tde)
    (call $td) (call $s (i32.const 0x1290)) (call $fx (f64.div (f64.load offset=32 (local.get $a)) (f64.const 1024)) (i32.const 2)) (call $tde)
    (call $td) (call $fx (f64.div (f64.load offset=40 (local.get $a)) (f64.const 1024)) (i32.const 2)) (call $tde)
    (call $td) (call $ui (i32.load offset=4 (local.get $a))) (call $tde)
    (call $flush (call $rowid (local.get $L) (local.get $seq)))
    (call $agg (local.get $L))
    (call $timing))

  (func $same (param $x i32) (param $y i32) (param $n i32) (result i32) (local $i i32)
    (block $done
      (loop $next
        (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
        (if (i32.ne (i32.load8_u (i32.add (local.get $x) (local.get $i))) (i32.load8_u (i32.add (local.get $y) (local.get $i))))
          (then (return (i32.const 0))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $next)))
    (i32.const 1))

  ;; ---------- the schedule ----------
  ;; Called by the host; returns how many ms to wait until the next call. Ticks are anchored to the start,
  ;; so they do not drift; slots missed (a throttled tab) are skipped instead of sent in a burst.
  (func (export "tick") (result f64) (local $t f64) (local $next f64)
    (local.set $t (call $now))
    (call $uptime)
    (if (global.get $paused) (then (return (f64.const 500))))
    (if (f64.ge (global.get $last_send) (f64.const 0))
      (then (call $add (i32.const 4) (f64.sub (local.get $t) (global.get $last_send)))))
    (global.set $last_send (local.get $t))
    (call $send (i32.const 1))   ;; IPv4
    (call $send (i32.const 0))   ;; IPv6, shown on top
    (call $timing)
    (global.set $tick_no (i32.add (global.get $tick_no) (i32.const 1)))
    (local.set $next (f64.add (global.get $anchor) (f64.mul (f64.convert_i32_u (global.get $tick_no)) (f64.const 1000))))
    (if (f64.lt (local.get $next) (local.get $t))
      (then
        (global.set $tick_no (i32.trunc_f64_u (f64.ceil (f64.div (f64.sub (local.get $t) (global.get $anchor)) (f64.const 1000)))))
        (local.set $next (f64.add (global.get $anchor) (f64.mul (f64.convert_i32_u (global.get $tick_no)) (f64.const 1000))))))
    (f64.max (f64.const 0) (f64.sub (local.get $next) (call $now))))

  ;; A button: 1 is pause / resume. After a pause the schedule starts again, and the gap is not jitter.
  (func (export "act") (param $code i32)
    (if (i32.ne (local.get $code) (i32.const 1)) (then (return)))
    (global.set $paused (i32.eqz (global.get $paused)))
    (if (i32.eqz (global.get $paused))
      (then
        (global.set $anchor (call $now))
        (global.set $tick_no (i32.const 0))
        (global.set $last_send (f64.const -1))))
    (call $s (select (i32.const 0x12b0) (i32.const 0x12a0) (global.get $paused)))
    (call $flush (i32.const 0x1150)))

  (func (export "init") (local $L i32) (local $a i32)
    (global.set $started (call $now))
    (global.set $anchor (global.get $started))
    (loop $lane
      (local.set $a (call $la (local.get $L)))
      (f64.store offset=48 (local.get $a) (f64.const -1))
      (f64.store offset=56 (local.get $a) (f64.const -1))
      (f64.store offset=16 (call $qa (local.get $L)) (global.get $started))
      (local.set $L (i32.add (local.get $L) (i32.const 1)))
      (br_if $lane (i32.lt_u (local.get $L) (i32.const 2))))
    (call $s (i32.const 0x4000)) (call $flush (i32.const 0x1000))
    (call $agg (i32.const 0)) (call $agg (i32.const 1))
    (call $timing)
    (call $uptime))

  ;; for the tests: format a number or a time into the output buffer, and say how long it came out
  (func (export "t_fx") (param $x f64) (param $dec i32) (result i32)
    (global.set $op (i32.const 0x10000)) (call $fx (local.get $x) (local.get $dec)) (i32.sub (global.get $op) (i32.const 0x10000)))
  (func (export "t_iso") (param $ms f64) (result i32)
    (global.set $op (i32.const 0x10000)) (call $iso (local.get $ms)) (i32.sub (global.get $op) (i32.const 0x10000)))
  (func (export "t_add") (param $k i32) (param $v f64) (call $add (local.get $k) (local.get $v)))
  (func (export "t_pct") (param $k i32) (param $p f64) (result f64) (call $pct (local.get $k) (local.get $p)))
  (func (export "t_std") (param $k i32) (result f64) (call $std (local.get $k)))
  (func (export "t_out") (param $i i32) (result i32) (i32.load8_u (i32.add (i32.const 0x10000) (local.get $i))))
)
