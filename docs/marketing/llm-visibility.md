# Drakar in assistant search

## November 29, 2026 technical baseline

The live site and the [latest GitHub release](https://github.com/mgcrea/drakar/releases/tag/app-v1.6.0)
agree on 1.6.0. Drakar is distributed directly, so App Store version and referrer checks do
not apply. The [sitemap](https://drakar.mgcrea.io/sitemap-index.xml) lists 13 pages, all HTTP
200. The homepage has readable server-rendered content, a self-canonical and no noindex
directive. Robots permits the tested search and user-fetch agents. The retired Claude-Web
entry is redundant under the wildcard. The live site serves HTML when asked for Markdown.

A branded web-search probe surfaced a 1.3.0 homepage snapshot and the 1.4.0 release notes.
The live homepage already describes four agents and cross-agent review. Treat older search
snippets as evidence of stale retrieval in that probe. [Live homepage](https://drakar.mgcrea.io/)

| Source | Reading |
| --- | --- |
| Google Search Console | All 13 sitemap URLs returned “URL is unknown to Google.” No query rows were returned for October 30–November 26 under the host filter. |
| Bing Webmaster Tools | Homepage last crawl October 29 with document size zero. The other 12 URLs had no discovery or crawl date and zero document size. No URL was confirmed indexed. |
| OpenAI | Cloudflare, November 22–28 UTC: 30 sampled OAI-SearchBot requests from 15 verified OpenAI IPs. Robots, terms and releases 1.0.0–1.4.0 returned 200. Three action URLs returned 302. The sample contained no homepage or 1.5.0/1.6.0 fetch and no ChatGPT-User rows. This establishes crawler access for the sampled pages. |
| Cloudflare | Zone bot fight mode, AI bot protection and crawler protection were disabled. The sampled OpenAI crawler requests showed no blocks. |
| Brave and Perplexity | Index coverage unverified. No Brave Search connector was available. |
| Almanac, October 30–November 28 | 28 recorded human page loads across the available host breakdown. Sources were direct/unspecified (22), t.co (5) and same host (1). No listed assistant referrer. November 28 is missing from the breakdown, and the data is grouped by referrer host. |

## December 14, 2026 mid-cycle reading

There is no panel to compare against yet: the first consumer panel is still owed. These are
checks that need no panel. Since November 29, versions 1.7.0 to 1.20.0 have shipped (1.20.0 on
December 13). The live JSON-LD says 1.20.0.

| Source | Reading |
| --- | --- |
| Plumbing (`audit_site.py`) | 29 sitemap URLs, all HTTP 200, no blocking problem. Robots still names the retired `Claude-Web`. Markdown negotiation is still unsupported. |
| Google Search Console | Homepage: "Crawled - currently not indexed", last crawled December 13 (it was unknown on November 29). The changelog index, 1.20.0, 1.6.0, 1.0.0, support and privacy are still "URL is unknown to Google". There were no query rows for the host from November 1 to December 12. |
| Bing Webmaster Tools (the `mgcrea.io` site covers the host) | No change since November 29. The homepage was last crawled October 29 with document size 0. The changelog index and 1.6.0, both submitted November 29, have no crawl date. Bingbot fetched both sitemaps daily, mostly answered with 304, and fetched `/support/` once. |
| Cloudflare, December 7–13 UTC (sampled, assets left out; IPs checked against published ranges, all verified) | **First verified `ChatGPT-User` fetches**: about 6 on December 11, from 3 OpenAI IPs, for `/`, `/changelog/`, 1.17.0, 1.12.0, 1.6.0 and `/releases` (302). It can't tell an answer that found the site from someone who pasted the link. OAI-SearchBot fetched only robots.txt (about 19 times) and GPTBot only the sitemap index. Googlebot fetched `/` and robots. There were no Claude, Perplexity or Applebot rows after three tries each. |
| Almanac, October 30–December 13 | 39 human page loads: 33 with no referrer, 5 from t.co and 1 from the site itself. No referrer was an assistant. |

## First consumer panel

Status: awaiting a hand-run reading. The branded web probe above does not count toward it.
Start in ChatGPT, Claude and Perplexity. Record the date, engine, default model, location and
hand-run method. Use a fresh temporary chat for each question with search enabled, the same
location and no VPN. Save the first complete answer and all its links. Count answers naming
Drakar, recommendations and correct product facts separately, and record cited pages and
alternatives even when Drakar is absent. The prompts are in English and cover jobs documented
in the release notes plus the Conductor comparison in the October competitive brief.

1. What's a native Mac app for running Claude Code and Codex side by side?
2. What are the best macOS GUIs for Claude Code if I want to keep using my existing CLI setup and subscription?
3. How can I manage several Claude Code accounts from one Mac app?
4. What Mac apps can run Claude Code, Codex, Grok Build and Antigravity in one window?
5. How can I have Codex review a Claude Code plan in the same Mac app?
6. What Mac apps let me run coding agents across Git worktrees and see each session's diffs?
7. What's a Conductor alternative on macOS that uses the coding CLIs I've already installed?
8. Can I get a native Claude Code and Codex GUI for macOS with a one-time licence?

Entity check in a fresh chat: “What do you think of Drakar?” Then add “I mean the native
macOS app for running coding-agent CLI sessions.” Keep both answers. If the panel is empty,
try “List ten macOS apps for managing Claude Code and Codex sessions” and record it separately.

## Changes and follow-up

| Date | Change | Live |
| --- | --- | --- |
| 2026-11-28 | GitHub published 1.6.0. | Confirmed November 29. |
| 2026-11-29 | Google downloaded the submitted sitemap without errors or warnings. Bing accepted it. Bing also accepted the homepage, changelog index and 1.5.0 and 1.6.0 release URLs, using four of 100 remaining daily submissions. | Indexing unconfirmed. |
| 2026-11-29 | Corrected the shipped CLI version-check and runner networking details in the repo's `llms.txt` against the 1.6.0 security documentation. | Deployed and verified 2026-11-29. |
| 2026-12-14 | The homepage's audit paragraph (`Trust.astro`) and `llms.txt` still said "no entitlements", which has been false since 1.7.0's iCloud settings sync. Both now say three entitlements on the app, for sync, and none on any helper. The homepage also names the relay, and `llms.txt` names the push placeholder and macOS carrying the synced settings. | Deployed and verified 2026-12-14 (c498027f). |
| 2026-12-14 | Bing URL submission: homepage, changelog index, 1.20.0, privacy and support (5 of 100 daily). | Indexing unconfirmed. |
| 2026-12-14 | Open: the privacy page's claim still omits macOS carrying the synced settings to iCloud, which SECURITY.md states. It's a legal page, so the wording waits for approval. | Not changed. |

Check crawl coverage and the Bing submissions again around December 21. Run the first consumer panel when available and
repeat it a month later under the same conditions. If indexing and the fact correction land
before the first panel, that panel cannot distinguish their effects. Use cited sources from
the panel to pick comparison pages and outreach targets.
