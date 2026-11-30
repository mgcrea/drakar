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

Check crawl coverage again on December 6. Run the first consumer panel when available and
repeat it a month later under the same conditions. If indexing and the fact correction land
before the first panel, that panel cannot distinguish their effects. Use cited sources from
the panel to pick comparison pages and outreach targets.
