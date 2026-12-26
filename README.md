# Kuki.Schmuki.Tisipuki:// @NoSocial.Net

[![Donate](https://img.shields.io/badge/%E2%99%A5_Donate-GitHub_Sponsors-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/ivan-khvostishkov)

A single static page that shows your public IPv4 and IPv6 address and keeps measuring the path to AWS `checkip`.
It will be served at https://kuki.nosocial.net. To run it on your own machine, open `kuki.nosocial.net.html`
in a browser; it needs no server or build step.

![Kuki.Schmuki.Tisipuki:// measuring IPv6 and IPv4 (example addresses)](screenshot.png)

- IPv4 lane: `https://checkip.amazonaws.com/` (the host has only IPv4 DNS records).
- IPv6 lane: `https://checkip.global.api.aws/` (dual-stack). The badge shows whether the reply came over IPv6 or fell back to IPv4.
- Server address: the host's A or AAAA records, asked of both 1.1.1.1 (Cloudflare) and 8.8.8.8 (Google) over DNS-over-HTTPS. The lookups are encrypted and skip your provider's DNS. The resolvers are reached by IP address, so their own names are not looked up in plain text either. Asked every second by the DNS lanes.
- DNS lanes: 1.1.1.1 and 8.8.8.8, asked over HTTPS (DNS-over-HTTPS, JSON) every second for the checkip hosts' addresses, A and AAAA in turn. They feed the server lines and get their own log rows, aggregates and RTT jitter.
- Polls all four lanes every 1 s, concurrently. Each request is cut off after 2 s connect plus 2 s response. Timeouts and errors count as 4000 ms in the aggregates.
- Retries: while a lane's request is unanswered (timed out, failed, or not back within the second), the lane sends no new request; it retries the same one every second, under the same #, until an attempt is answered. The queue column is the attempts in flight: a retry is the same request going in again, so it grows only while attempts overlap (each waits up to 4 s); the counters show its time-weighted average, standard deviation, min and max, and the number of retries.
- Reference latencies in the Time and space card, the least time light in vacuum needs: around the Earth's equator 133.7 ms; to a geostationary satellite and back (GOES 15, 2 × 35,800 km) 238.8 ms; to the Moon (384,400 km, mean) 1282.2 ms one way. The Earth, GOES 15 and the Moon link to their views in NASA's Eyes on the Solar System, which is also the source of the figures: the Earth's equatorial radius of 6,378.137 km in its model, GOES 15 "about 35,800 km above the Earth", the Moon "an average of 384,400 km away". Eyes can also show the live distance between two bodies.
- Log (newest first): response and rtt latency; HTTP status; bytes sent and read per request (the totals are in the counters under each aggregates table).
- Persist (storage button): after asking, keeps the log in IndexedDB (one database, `kuki`, one record per row), so it survives restarts; a log kept in local storage by an earlier version is moved over and its key removed; each run is headed by when it started. Turning it off asks before removing the stored data. The bin button next to it starts the log and every metric again from zero, the stored log included, after asking.
- Browser card: the User-Agent string and client hints the browser sends, and how many cookies, local and session storage keys (with how much of the browser's ≈5 MiB is left, counted in UTF-16 as Safari does), IndexedDB (the stored log's records and size, so you can see it is gone after deleting), the Cache API (the app's offline files) and the browser's site data estimate (used, quota and free) and service workers this site has. The page sets no cookies; its service worker keeps only the app's own files, and IndexedDB holds only the `kuki` database, and only while persist is on. It also shows the TLS certificate serial number of kuki.nosocial.net, recorded on a trusted network and listed below, linked to its Certificate Transparency record on bgp.he.net, so you can compare it with what your own browser shows. The help (?) explains how, and how to check storage and turn on encrypted DNS in each major browser.
- Window button: shows the Browser card (hidden by default; hidden, the live metrics fit on one screen with the log below). Like the help, it goes into reports only when shown.
- Mark (above the log, on the right): a live UTC clock, hh:mm:ss.sss ±N ms, N being the time between its last two redraws (page responsiveness). Pressing it logs a row in the time lane at that exact moment, with location, speed and altitude when location is on; its rtt is that ±N, the device's own lane (CPU, memory, UI); marks are waypoints in the GPX. Tapping such a row opens a palette (red, orange, yellow, green, cyan, blue, magenta, white, gray, black) that colours the row; the colour is stored with the log and kept in reports.
- IP addresses link to their page on bgp.he.net.
- Under each address: ip age (since the last answer) and dns age (since the last DNS answer), then, when that applies, "no IPv6 path", "ip changed 2× (3 seen)" and "dns 9 seen": every distinct address the resolvers returned so far, which can show that a host has more addresses than one answer lists. DNS rows show the first address of the answer and how many more came with it ("52.0.0.1 +7": eight in all).
- Location (pin button, off by default): asks for the location and logs it with every request: rounded coordinates, linked to the local time and time zone there on timeanddate.com (for a map, copy the place from there or download the GPX), plus the age of the fix in seconds (age s) and its error radius in metres (Δ m). Every row's send time links to timeanddate's time zone converter, set to that moment. Once two requests are located, the lat°, lon° header downloads the route as a GPX file (Wikiloc, Strava, Google Earth, OsmAnd…), the track plus a waypoint at every timeout or failure; downloaded reports carry it too. km/h is the ground speed: from each fix back to the first earlier one taken at least 3 s before (fix time = sent at − age; the ages are whole seconds) and farther away than twice the two error radii added, so a wandering fix while standing still reads as a dash, not as speed. The Time and space card shows the latest ground speed with its ± and the acceleration in g. The ± comes from 100 simulated draws of both fixes (each age anywhere that rounds to the value shown, each position 0 to 2 × its accuracy away in a random direction); tapping the speed shows those draws as two dot clouds in a square, and the calculation step by step, from the two latest speeds whose intervals' middles are at least 3 s apart (braking is negative); its reference line adds the speed of sound (1,235 km/h, air at 20 °C) and of light (1,079,252,849 km/h). alt m is the GPS altitude with its accuracy (web pages cannot read the phone's barometer); the GPX carries it as elevation. The location never leaves the page; only the links and the GPX carry it, when you click them.
- Works offline, and can be installed as an app ("Add to Home Screen" or "Install app"). A service worker (`sw.js`) keeps the app's own files in the browser's cache, so it opens instantly even without internet. It starts measuring right away: the failures are logged, and the stats are already running when the connection comes back. Requests to checkip and the DNS resolvers never go through the cache.
- Heartbeat (heart button, off by default): the heart's outline blinks whenever an answer comes back, even with the sound off; pressed, it turns red and sounds like a patient monitor, with pitches measured from a TV one: a short 3469 Hz beep whenever an answer comes back (once a second while all is well), a fast 2620 Hz alarm while a request is retried after a timeout, an HTTP error or no answer within the second (struggling, maybe not dead), and a 697 Hz flat line while it is retried after failing outright (no network at all). Both last until every lane is answered again. The sound channel opens once and plays continuously until it is turned off; nothing is restarted or rewound. One `<audio>` element loops near silence the whole time, because a playing media element is what phones keep running with the screen locked. The beeps are scheduled into one Web Audio channel that also stays open. Each tick also schedules the alarm 2.5 s ahead and cancels the previous one. So if the page is ever frozen, the audio system plays it by itself. The lock screen shows "Kuki.Schmuki.Tisipuki://" as the player.
- Report (download button): saves the results as one HTML file (date and time in UTC) to send as a document, or to open and print, choosing "Save as PDF" for a PDF (landscape on desktop, portrait on a phone). In the app added to an iPhone home screen, which cannot download or print, the button opens the share sheet instead. Page 1 holds the measurements, page 2 (the back, in duplex) the Browser card on its own if it is shown, and then the log starts on a new page. Every table fits the page width.
- Aggregates per lane: n, avg, stddev, and the 1σ/2σ/3σ percentiles (p68.27/p95.45/p99.73), min and max. Also shows the send interval and its jitter, and RTT jitter (RFC 3550).

Browser limits: a page cannot pin the IP family, and cannot see the peer address it connected to. Without a
`Timing-Allow-Origin` header it also cannot see connection timing or header byte counts, and AWS checkip sends no such header,
so bytes sent is an estimate of the HTTP/1.1-equivalent request size.

## TLS certificate serial number

The certificate serial number your browser should see for kuki.nosocial.net, recorded on a trusted network on 2026-12-11. The same digits mean nothing between you and the internet is replacing certificates. It changes when the certificate is renewed; every certificate issued for the host is listed in its [Certificate Transparency record on bgp.he.net](https://bgp.he.net/dns/kuki.nosocial.net#_SearchTab).

| Host | Serial number | Valid until |
|---|---|---|
| kuki.nosocial.net | `41:F1:BE:D5:62:EC:AF:6B:CC:D9:B5:D4:0F:61:A3:C9` | 2027-06-27 |

## Why Kuki.Schmuki.Tisipuki://

Kukis, schmukis and tisipukis: the cookies, and the cookie-like things around them, that stand between people and the sites they open.

It is a disaster that the web still runs on HTTP: HyperText Transfer Protocol. Hyper. *Text.* A protocol made for linked documents is fine
for documents, so Wikipedia on it is fine. YouTube or Instagram on it is not.

Look at what is piled on top of it instead:

- Vendors asking you to try a different browser, clear the cache and delete cookies before they will look at a problem.
  And the worst one: "please record a HAR file reproducing the error".
- Redirects, SSO round trips and cookies on every step of the way.
- URLs that are never clean, with `utm_` parameters and tracking IDs, because everyone tries to follow you around the web and show you ads.
- Still no simple way to center a div.
- Dependency hell: hundreds of libraries and subrequests per page, jQuery on every site, and all of the JavaScript obfuscated anyway.
- HTML, which is not a programming language, used as one. WebAssembly is getting closer, but it is not there yet.
- Web apps wrapped into Electron instead of being written as normal native apps.

The web should not have been built like this in the first place. This tool goes the other way: one small file with no dependencies,
no cookies, no storage, no trackers and no build step. It runs straight from disk, just as well as from a server.

These legacy dinosaur technologies must not stand in the way of the user experience anymore. So the same tool also exists
in WebAssembly: [kuki.nosocial.net/wasm](https://kuki.nosocial.net/wasm/), one hand-written source file,
[`wasm/kuki.wat`](wasm/kuki.wat), assembled with nothing but the
[WebAssembly reference interpreter](https://github.com/WebAssembly/spec). JavaScript is left with only what
WebAssembly still cannot do by itself: read the clock, send a request and touch the page.
