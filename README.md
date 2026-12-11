# Kuki.Schmuki.Tisipuki:// @NoSocial.Net

[![Donate](https://img.shields.io/badge/%E2%99%A5_Donate-GitHub_Sponsors-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/ivan-khvostishkov)

A single static page that shows your public IPv4 and IPv6 address and keeps measuring the path to AWS `checkip`.
It will be served at https://kuki.nosocial.net. To run it on your own machine, open `kuki.nosocial.net.html`
in a browser; it needs no server or build step.

- IPv4 lane: `https://checkip.amazonaws.com/` (the host has only IPv4 DNS records).
- IPv6 lane: `https://checkip.global.api.aws/` (dual-stack). The badge shows whether the reply came over IPv6 or fell back to IPv4.
- Server address: the host's A or AAAA records, asked of both 1.1.1.1 (Cloudflare) and 8.8.8.8 (Google) over DNS-over-HTTPS. The lookups are encrypted and skip your provider's DNS. The resolvers are reached by IP address, so their own names are not looked up in plain text either; `cloudflare-dns.com` and `dns.google` are only a fallback.
- Polls both lanes every 1 s, concurrently. Each request is cut off after 2 s connect plus 2 s response. Timeouts and errors count as 4000 ms in the aggregates.
- Log (newest first): connect, request, response and rtt latency; HTTP status; bytes sent and read per request and in total.
- Browser card: the User-Agent string and client hints the browser sends, and how many cookies, local and session storage keys, other site data and service workers this site has. All of them must be 0: the page stores nothing. It also shows the TLS certificate SHA-256 fingerprints of kuki.nosocial.net and both checkip hosts. The deploy workflow records them from GitHub's network, so you can compare them with what your own browser shows. The help (?) explains how, and how to check storage and turn on encrypted DNS in each major browser.
- IP addresses link to their page on bgp.he.net.
- Works offline, and can be installed as an app ("Add to Home Screen" or "Install app"). A service worker (`sw.js`) keeps the app's own files in the browser's cache, so it opens instantly even without internet. It starts measuring right away: the failures are logged, and the stats are already running when the connection comes back. Requests to checkip and the DNS resolvers never go through the cache.
- Heartbeat (heart button, off by default): a soft "lub-dub" with every second's requests, and two high beeps when a request fails or times out. The sound channel opens once and plays continuously until it is turned off; nothing is restarted or rewound. One `<audio>` element loops near silence the whole time, because a playing media element is what phones keep running with the screen locked. The beats are scheduled into one Web Audio channel that also stays open. Each tick also schedules the beeps 2.5 s ahead and cancels the previous ones. So if the page is ever frozen, the audio system plays them by itself. It also asks for GPS and logs every request's location with an Apple Maps link; the location never leaves the page. The lock screen shows "Kuki.Schmuki.Tisipuki://" as the player.
- Print (printer button): prints the results as a report (date and time in UTC; landscape on desktop, portrait on a phone) to send as a document. Choose "Save as PDF" in the print dialog.
- Aggregates per lane: n, avg, stddev, and the 1σ/2σ/3σ percentiles (p68.27/p95.45/p99.73), min and max. Also shows the send interval and its jitter, and RTT jitter (RFC 3550).

Browser limits: a page cannot pin the IP family, and cannot see the peer address it connected to. Without a
`Timing-Allow-Origin` header it also cannot see connect and request timing or header byte counts, and AWS checkip sends no such header.
Those columns show `n/a`; bytes sent is an estimate of the HTTP/1.1-equivalent request size.

## Release and deploy

The version lives in one place: `const APP_VERSION = 'x.y.z';` in `kuki.nosocial.net.html`; the footer shows it. Nothing needs bumping for a deploy. The workflow stamps every build as `APP_VERSION+commit` into the page and `sw.js`. Every commit therefore names a new service-worker cache, installed apps pick up the new build in the background, and an open page offers a reload instead of losing its stats.

`.github/workflows/dist.yml` builds `dist/`: `kuki.nosocial.net.html` copied to `index.html` (what Amplify serves for `/`) and kept under its own name, plus `sw.js`, `manifest.webmanifest`, `icons/` and `customHttp.yml` on every push and uploads it as an artifact. GitHub serves that artifact as a zip that can go straight into Amplify's "Deploy without Git provider".
To deploy from Actions, open Actions → dist → Run workflow and tick "Deploy to AWS Amplify". The deploy job needs these repository settings:

- Secrets: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `AWS_SESSION_TOKEN` (only for temporary credentials)
- Variables: `AWS_REGION`, `AMPLIFY_APP_ID`, `AMPLIFY_BRANCH_NAME`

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

These legacy dinosaur technologies must not stand in the way of the user experience anymore.
