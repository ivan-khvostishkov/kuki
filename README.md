# Kuki/Schmuki/Tisipuki by NoSocial.Net

A single static page that shows your public IPv4 and IPv6 address and keeps measuring the path to AWS `checkip`.
It will be served at https://kuki.nosocial.net. To run it on your own machine, open `index.html`
in a browser; it needs no server or build step.

- IPv4 lane: `https://checkip.amazonaws.com/` (the host has only IPv4 DNS records).
- IPv6 lane: `https://checkip.global.api.aws/` (dual-stack). The badge shows whether the reply came over IPv6 or fell back to IPv4.
- Self lane: `https://kuki-schmuki-tisipuki.nosocial.net/` (hard-coded), this page itself, downloaded in full every second, with its size reported. It is one small file with no dependencies, so it tells you whether a small page loads on a shaky connection where heavy sites fail. The deployment sends `Access-Control-Allow-Origin: *` and `Timing-Allow-Origin: *` (`deploy/customHttp.yml`), so this lane also gets connect and request timing and exact byte counts.
- Server address: the host's A or AAAA records, looked up over DNS-over-HTTPS (Cloudflare, then Google as fallback).
- Polls both lanes every 1 s, concurrently. Each request is cut off after 2 s connect plus 2 s response. Timeouts and errors count as 4000 ms in the aggregates.
- Log (newest first): connect, request, response and rtt latency; HTTP status; bytes sent and read per request and in total.
- Aggregates per lane: n, avg, stddev, and the 1σ/2σ/3σ percentiles (p68.27/p95.45/p99.73), min and max. Also shows the send interval and its jitter, and RTT jitter (RFC 3550).

Browser limits: a page cannot pin the IP family, and cannot see the peer address it connected to. Without a
`Timing-Allow-Origin` header it also cannot see connect and request timing or header byte counts, and AWS checkip sends no such header.
Those columns show `n/a`; bytes sent is an estimate of the HTTP/1.1-equivalent request size.

## Release and deploy

The version lives in one place: `const APP_VERSION = 'x.y.z';` in `index.html`. Bump it for every release; the footer shows it.

`.github/workflows/dist.yml` builds `dist/` (`index.html` + `customHttp.yml`) on every push and uploads it as an artifact. GitHub serves that artifact as a zip that can go straight into Amplify's "Deploy without Git provider".
To deploy from Actions, open Actions → dist → Run workflow and tick "Deploy to AWS Amplify". The deploy job needs these repository settings:

- Secrets: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `AWS_SESSION_TOKEN` (only for temporary credentials)
- Variables: `AWS_REGION`, `AMPLIFY_APP_ID`, `AMPLIFY_BRANCH_NAME`
