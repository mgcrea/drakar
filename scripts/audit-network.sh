#!/usr/bin/env bash
# Falsify Drakar's network claim:
#
#   Drakar listens on one network socket, on 127.0.0.1, which answers only a client
#   holding this launch's token, and, only if you turn on its MCP server, a second one on
#   127.0.0.1, which answers only a client holding the token in your Keychain. Its session
#   host listens on one Unix socket, which only your own Drakar can reach. The only
#   connections Drakar opens of its own are Sparkle's, to check for and fetch updates, and
#   only once you said yes to update checks, and, when you open Settings › Agents, one
#   request each to where Claude Code, Codex and Antigravity publish their newest version
#   number, and, when you press Download in Settings › Voice, the Parakeet speech model
#   from Hugging Face (huggingface.co and its download hosts under hf.co), at a pinned
#   commit, with every file checked, and, once you pair an iPhone in Settings › iPhone, one
#   connection to Drakar's relay, or the one you name there, which carries what Drakar for
#   iPhone shows end to end encrypted: the relay cannot read it. Everything else that
#   reaches the network is the `claude`, `codex`, `agy`, `grok` or, once you name a runner,
#   `ssh` you installed, and, when you dictate with Apple's recognizer, macOS downloading
#   Apple's speech model if this Mac lacks it.
#
# (The MCP server's sentence is the one drafted for README and SECURITY.md, pending the
# person's review there; if theirs changes, this one follows.)
#
# A marketing claim CI can check is the property worth keeping (bastion's
# audit-listener.sh); this asserts the rules in Drakar/Services/IDEServer.swift's header,
# the session host's in DrakarKit's Host/UnixSocket.swift and HostServer.swift, and the
# MCP server's in Drakar/MCP/MCPServerController.swift. The MCP listener itself is
# swift-mcp-kit's (MCPKitLoopback), outside these sources: what is checked here is that
# Drakar adds no listener of its own for it, starts the kit's from one place, leaves it
# off until you turn it on, and keeps its token in the Keychain.
# Static rules prove the code cannot be talked into misbehaving by a setting; --running
# proves the live process does not; --app proves the artifact does not carry what the
# sources say they lack, so anyone can point it at the .app they downloaded and get the
# answer CI got.
#
#   scripts/audit-network.sh            # sources
#   scripts/audit-network.sh --running  # and the running app: lsof, the MCP server's port,
#                                       # lock files, the token, the session host's socket
#   scripts/audit-network.sh --app path/to/Drakar.app
#                                       # and the built bundle: every Mach-O swept for URL
#                                       # loading, DNS and TLS, with three exact allowances
#                                       # (Sparkle's URL loading, Drakar's Network.framework
#                                       # link and the CLI version check's and relay's URL
#                                       # loading, the voice framework's Parakeet download);
#                                       # Sparkle's defaults; exactly the five entitlements
#                                       # settings sync and voice need on the app and none
#                                       # elsewhere; the hardened runtime
#
# The Parakeet download's hosts and headers are held by swift-audio-models'
# HardenedFetcher (huggingface.co exactly, any subdomain of hf.co, HTTPS only, every redirect
# checked, no cookies, credentials, proxy or Authorization header), which is a dependency
# and outside these sources: its own tests check them. What this script holds is that the
# URL loading sits in the DrakarVoice framework alone, with exact symbols.
#
# Since Sparkle landed, the sources no longer hold all the code that ships: one binary
# dependency does networking on purpose, and a symbol table is the only place that shows.
# That is why the Bundle section discovers what to audit rather than being told, and
# spells its allowances out symbol by symbol (cupertino's audit-network.sh, by way of
# armada's). It also fails on what it could not read: a sweep whose tools printed nothing
# would otherwise pass every binary.
#
# Portable on purpose (BSD and GNU tools): it runs on CI as well as on this Mac. No
# `set -e`: a check that fails must be counted and reported, not end the script early
# and green, which is the silent death cupertino's audit once recorded.
set -uo pipefail

usage() { echo "usage: scripts/audit-network.sh [--running] [--app path/to/Drakar.app]" >&2; exit 2; }
running=0
app=""
while [ $# -gt 0 ]; do
  case "$1" in
    --running) running=1 ;;
    --app)
      # A path, not the next flag: `--app --running` would otherwise audit "./--running".
      [ $# -ge 2 ] || usage
      case "$2" in "" | --*) usage ;; esac
      app="$2"
      shift ;;
    *) usage ;;
  esac
  shift
done
# Made absolute before the cd below, so a path given from anywhere still names the bundle.
case "$app" in "" | /*) ;; *) app="$PWD/$app" ;; esac

cd "$(dirname "$0")/.."
# DrakarMCP is Drakar's too: the MCP server's tools, which must open no socket either.
# swift-mcp-kit, which holds the listener, is a dependency and is not listed.
# The Mac's code. Drakar for iPhone (apps/apple/DrakarMobile) and its notification extension
# (apps/apple/DrakarNotifications) are left out by name: their sockets are the phone's, which
# the privacy page's iPhone section covers, not this Mac's claim.
# DrakarRemote is in: the Mac links it, and it must open no socket of its own.
# DrakarVoice is in: the façade over the speech kit, which must load no URL of its own. The
# kit's downloader (swift-audio-models' AudioModels) is a dependency and is not listed, as
# swift-mcp-kit is not; the Bundle section holds the framework that carries it to exact
# symbols.
SOURCES="apps/apple/Packages/AgentKit/Sources apps/apple/Drakar apps/apple/DrakarHost apps/apple/Packages/DrakarKit/Sources apps/apple/Packages/DrakarMCP/Sources apps/apple/Packages/DrakarRemote/Sources apps/apple/Packages/DrakarVoice/Sources"
failures=0
checked=0

pass() { checked=$((checked + 1)); printf '  ok    %s\n' "$1"; }
fail() { checked=$((checked + 1)); failures=$((failures + 1)); printf '  FAIL  %s\n' "$1"; }
# Swift lines only, comments dropped, so a rule quoted in a comment cannot satisfy it.
code() { grep -rhE --include='*.swift' "$1" $SOURCES | grep -vE '^[[:space:]]*//'; }
count() { code "$1" | wc -l | tr -d ' '; }
# Matches in one file, comments dropped: every one, so two on one line count as two.
count_in() { grep -vE '^[[:space:]]*//' "$2" 2>/dev/null | grep -oE "$1" | wc -l | tr -d ' '; }
# The files whose code matches, comments dropped as in code(), one per line.
where() {
  grep -rHE --include='*.swift' "$1" $SOURCES | grep -vE '^[^:]*:[[:space:]]*//' \
    | cut -d: -f1 | LC_ALL=C sort -u
}

echo "Sources"

# The IDE bridge's. Still one with the MCP server built in: its listener is the kit's.
n=$(count 'NWListener\(')
[ "$n" -eq 1 ] && pass "exactly one NWListener" || fail "expected one NWListener, found $n"

code 'requiredLocalEndpoint = \.hostPort\(host: \.ipv4\(\.loopback\)' >/dev/null \
  && pass "listener bound to 127.0.0.1" || fail "listener not bound to the loopback address"

code 'acceptLocalOnly = true' >/dev/null \
  && pass "non-local clients refused" || fail "acceptLocalOnly is not set"

wide=$(code '"0\.0\.0\.0"|INADDR_ANY|in6addr_any|\.ipv4\(\.any\)|\.ipv6\(\.any\)|host: "::"' | wc -l | tr -d ' ')
[ "$wide" -eq 0 ] && pass "no wildcard address anywhere" || fail "$wide wildcard address(es)"

code '"x-claude-code-ide-authorization"' >/dev/null && code 'status: \.reject' >/dev/null \
  && pass "upgrade refused without the token" || fail "no token check before the upgrade"

code 'posixPermissions: 0o600' >/dev/null && code 'posixPermissions: 0o700' >/dev/null \
  && pass "lock files created 0600, folders 0700" || fail "lock file permissions not set"

n=$(count 'socket\(AF_UNIX')
[ "$n" -eq 1 ] && pass "exactly one Unix socket, the session host's" \
  || fail "expected one socket(AF_UNIX, found $n"

# No IPv4 or IPv6 socket of Drakar's own, by any route: socket(), bind() and listen() take
# an address family or an address of one, and neither may be an internet one anywhere.
inet=$(count 'AF_INET|PF_INET|sockaddr_in')
[ "$inet" -eq 0 ] && pass "no IPv4 or IPv6 socket, bind or listen" \
  || fail "$inet line(s) naming AF_INET, PF_INET or sockaddr_in"

# And the BSD calls themselves only where the session host's Unix socket is made, so a
# listener cannot grow elsewhere with an address that rule does not spell. A function of
# Drakar's own that happens to share a name is declared with `func socket(` and the like:
# only that declaration is left out, not every line that holds a `func`.
raw=$(grep -rHE --include='*.swift' '(Darwin\.|^|[^A-Za-z0-9_.])(socket|bind|listen)\(' $SOURCES \
  | grep -vE '^[^:]*:[[:space:]]*//' | grep -vE 'func (socket|bind|listen)\(' | cut -d: -f1 \
  | LC_ALL=C sort -u)
[ "$raw" = apps/apple/Packages/DrakarKit/Sources/DrakarKit/Host/UnixSocket.swift ] \
  && pass "socket(), bind() and listen() only in the session host's UnixSocket.swift" \
  || fail "socket(), bind() or listen() called in: $(echo $raw)"

# The MCP server. Its listener is swift-mcp-kit's LoopbackListener, which binds 127.0.0.1
# and checks the bearer token before any request reaches a tool; Drakar makes one, in the
# controller, and nowhere else starts another (`LoopbackListener(` or `.init(`).
n=$(count 'LoopbackListener(\.init)?\(')
made_in=$(where 'LoopbackListener(\.init)?\(')
[ "$n" -eq 1 ] && [ "$made_in" = apps/apple/Drakar/MCP/MCPServerController.swift ] \
  && pass "one MCP listener, made only in MCPServerController" \
  || fail "expected one LoopbackListener( in MCPServerController.swift, found $n in: $(echo $made_in)"

# Off until you turn it on: every @Preference (or @AppStorage) of the switch defaults to
# false, no line names the key beside `true`, no file holding one of those assigns
# `isEnabled = true` (the switch's own Toggle is how you turn it on), and the key is spelled
# once, so no other read of it can bring its own default.
stores=$(count '@(Preference|AppStorage)\(MCPSettingsKey\.enabled\)')
off=$(count '@(Preference|AppStorage)\(MCPSettingsKey\.enabled\) private var [a-zA-Z]* = false')
on=$(count 'MCPSettingsKey\.enabled.*true|true.*MCPSettingsKey\.enabled')
switch_files=$(where '@(Preference|AppStorage)\(MCPSettingsKey\.enabled\)')
if [ -n "$switch_files" ]; then
  on=$((on + $(grep -hE '(^|[^A-Za-z0-9_])isEnabled[[:space:]]*=[[:space:]]*true([^A-Za-z0-9_]|$)' \
    $switch_files | grep -vE '^[[:space:]]*//' | wc -l | tr -d ' ')))
fi
keys=$(count '"drakar\.mcp\.enabled"')
[ "$stores" -gt 0 ] && [ "$stores" -eq "$off" ] && [ "$on" -eq 0 ] && [ "$keys" -eq 1 ] \
  && pass "MCP server off by default ($stores switch(es), all false)" \
  || fail "MCP switch: $off of $stores @Preference default to false, $on line(s) set it true, key spelled $keys time(s)"

# The token is the kit's Keychain store, made only by the controller.
made_in=$(where 'KeychainTokenStore(\.init)?\(service:')
[ "$made_in" = apps/apple/Drakar/MCP/MCPServerController.swift ] \
  && pass "MCP token kept in the Keychain, by MCPServerController" \
  || fail "KeychainTokenStore(service: expected only in MCPServerController.swift, found in: $(echo ${made_in:-nothing})"

code 'chmod\(directory\.path, 0o700\)' >/dev/null \
  && pass "session host folder made 0700" || fail "session host folder mode not set"

code 'chmod\(url\.path, 0o600\)' >/dev/null \
  && pass "session host socket made 0600 before it listens" \
  || fail "session host socket mode not set"

code 'LOCAL_PEERTOKEN' >/dev/null && code 'certificate leaf\[subject\.OU\]' >/dev/null \
  && code 'and identifier ' >/dev/null && code 'getpeereid' >/dev/null \
  && pass "session host lets in only the user's own Drakar (uid, identifier, team)" \
  || fail "session host peer check missing"

# Outgoing networking, in two places: Settings › Agents' version check (Services/
# CLIUpdates.swift), which asks where each agent CLI's vendor publishes its newest version,
# and Drakar for iPhone's relay connection (Remote/RelayConnection.swift). Everything below
# pins each to what the claim says.
OUTGOING='URLSession|NWConnection\((host|to):|NWBrowser|CFStreamCreatePairWithSocket|getaddrinfo'
CLI_CHECK=apps/apple/Drakar/Services/CLIUpdates.swift
CLI_RELEASE=apps/apple/Packages/DrakarKit/Sources/DrakarKit/CLIRelease.swift
RELAY_CONNECTION=apps/apple/Drakar/Remote/RelayConnection.swift
REMOTE_LINK=apps/apple/Drakar/Remote/RemoteLink.swift
outgoing_in=$(where "$OUTGOING")
outgoing_expected=$(printf '%s\n%s\n' "$CLI_CHECK" "$RELAY_CONNECTION" | LC_ALL=C sort)
loads=$(count 'URLSession\.shared\.data\(for: request\)')
[ "$outgoing_in" = "$outgoing_expected" ] && [ "$loads" -eq 1 ] \
  && [ "$(count_in "$OUTGOING" "$CLI_CHECK")" -eq 1 ] \
  && pass "outgoing networking only in the CLI version check (one URLSession load) and the relay connection" \
  || fail "outgoing networking expected in $CLI_CHECK (once) and $RELAY_CONNECTION; found in: $(echo ${outgoing_in:-nothing}) ($(count_in "$OUTGOING" "$CLI_CHECK") line(s) in the CLI check)"

# The relay connection: one WebSocket, to the relay host it is given, and nothing else a
# URL session can do. One request, built from `wss://<host>/v1/mac/<id>`; no data, upload or
# download task; not the shared session.
ws_tasks=$(count_in 'webSocketTask\(with:' "$RELAY_CONNECTION")
other_tasks=$(count_in 'dataTask|downloadTask|uploadTask|data\(for:|data\(from:|bytes\(for:|URLSession\.shared' "$RELAY_CONNECTION")
relay_requests=$(count_in 'URLRequest\(' "$RELAY_CONNECTION")
relay_urls=$(count_in 'URL\(string: "wss://\\\(host\)/v1/mac/\\\(macID\)"\)' "$RELAY_CONNECTION")
# And tied together: the one URL the file makes is the relay's, the one request is made of
# it, and the one WebSocket of that request.
any_urls=$(count_in 'URL\(string:|URL\(fileURLWithPath:|URLComponents' "$RELAY_CONNECTION")
from_url=$(count_in 'URLRequest\(url: url\)' "$RELAY_CONNECTION")
from_request=$(count_in 'webSocketTask\(with: request\)' "$RELAY_CONNECTION")
[ "$ws_tasks" -eq 1 ] && [ "$other_tasks" -eq 0 ] && [ "$relay_requests" -eq 1 ] && [ "$relay_urls" -eq 1 ] \
  && [ "$any_urls" -eq 1 ] && [ "$from_url" -eq 1 ] && [ "$from_request" -eq 1 ] \
  && pass "the relay connection is one WebSocket, of the one request, to wss://<relay>/v1/mac/<id>, nothing else" \
  || fail "RelayConnection: webSocketTask $ws_tasks (1), of the request $from_request (1), other loads $other_tasks (0), URLRequests $relay_requests (1) of the relay URL $from_url (1), URLs $any_urls (1), relay URLs $relay_urls (1)"

# It exists only while a phone is paired or being paired, or a revoke is owed to the relay:
# made by RemoteLink alone, through its one `connect()`, which only these three call: at
# launch when a phone is paired or a revoke is owed, when the person presses Pair iPhone, and
# when they revoke a phone while the relay is out of reach.
makers=$(where 'RelayConnection\(host:')
guarded=$(count_in 'if !devices\.isEmpty \|\| !store\.pendingRevokes\(\)\.isEmpty \{ connect\(\) \}' "$REMOTE_LINK")
revoking=$(count_in 'if status == \.connected \{ flushRevokes\(\) \} else \{ connect\(\) \}' "$REMOTE_LINK")
connects=$(count_in '(^|[^A-Za-z.])connect\(\)' "$REMOTE_LINK")
[ "$makers" = "$REMOTE_LINK" ] && [ "$guarded" -eq 1 ] && [ "$revoking" -eq 1 ] && [ "$connects" -eq 4 ] \
  && pass "the relay connection is made only by RemoteLink: with a phone paired, when pairing, or to deliver a revoke" \
  || fail "RelayConnection made in: $(echo ${makers:-nothing}); guarded launch: $guarded (1); revoke: $revoking (1); connect() calls: $connects (4: the definition, launch, Pair iPhone, a revoke)"

# The relay it reaches: Drakar's, or the one the person names in Settings › iPhone. One
# default, in one place.
relay_hosts=$(where 'relay\.drakar\.mgcrea\.io')
[ "$relay_hosts" = "$REMOTE_LINK" ] && [ "$(count_in 'relay\.drakar\.mgcrea\.io' "$REMOTE_LINK")" -eq 1 ] \
  && pass "the default relay is named once, in RemoteLink" \
  || fail "relay.drakar.mgcrea.io expected once, in $REMOTE_LINK; found in: $(echo ${relay_hosts:-nothing})"

# The addresses it may read: exactly these three, in CLIRelease and nowhere else in the
# code a fetch can see. Adding a host is changing the claim, and this list with it.
CLI_HOSTS='downloads.claude.ai
registry.npmjs.org
antigravity-cli-auto-updater-974169037036.us-central1.run.app'
hosts=$(grep -vE '^[[:space:]]*//' "$CLI_RELEASE" 2>/dev/null \
  | grep -oE 'https://[^/"\\]+' | sed 's|https://||' | LC_ALL=C sort -u)
[ "$hosts" = "$(printf '%s\n' "$CLI_HOSTS" | LC_ALL=C sort -u)" ] \
  && pass "CLI version check reads only $(printf '%s\n' "$CLI_HOSTS" | wc -l | tr -d ' ') named addresses" \
  || fail "CLIRelease's addresses are not the claim's three: $(echo ${hosts:-nothing})"

# Every fetch takes one of CLIRelease's URLs, and nothing else builds a request there.
fetches=$(grep -vE '^[[:space:]]*//' "$CLI_CHECK" | grep -cE 'await fetch\(')
named=$(grep -vE '^[[:space:]]*//' "$CLI_CHECK" | grep -cE 'await fetch\(CLIRelease\.(claudeURL\(channel: channel\)|codexURL|agyURL)\)')
requests=$(grep -vE '^[[:space:]]*//' "$CLI_CHECK" | grep -cE 'URLRequest\(')
[ "$fetches" -eq 3 ] && [ "$named" -eq 3 ] && [ "$requests" -eq 1 ] \
  && pass "each fetch reads a CLIRelease address, through one URLRequest" \
  || fail "fetches: $fetches, of CLIRelease's: $named, URLRequests: $requests (expected 3, 3, 1)"

# It runs only when Settings › Agents asks: CLIUpdates' check is called from that pane
# alone, and the URL-loading code is not reachable by another name.
callers=$(where 'updates\.check\(|CLIUpdates\.shared\.check\(')
[ "$callers" = apps/apple/Drakar/Views/AgentsSettingsPane.swift ] \
  && pass "the version check is asked for only by Settings › Agents" \
  || fail "CLIUpdates.check expected only from AgentsSettingsPane.swift, found in: $(echo ${callers:-nothing})"

# The HTML preview (Views/HTMLPreviewView.swift): WebKit, whose loads run in its own
# networking process, out of reach of the symbol sweep below. It is the one web view, and
# its configuration holds all four locks: every load served by Drakar's scheme handler,
# the content blocker (refusing everything but that scheme, data:, blob: and about:,
# compiled before the page loads), a dead loopback proxy with no fallback, and no WebRTC:
# WebKit's peer connection switch with the start script as a second lock; Safe Browsing
# off, force-click previews off; links opening anything outside only right after a real
# click. The policy the handler sends with every answer is pinned in
# Services/HTMLPreview.swift, directive by directive.
HTML_VIEW=apps/apple/Drakar/Views/HTMLPreviewView.swift
HTML_RULES=apps/apple/Drakar/Services/HTMLPreview.swift
web_views=$(where 'import WebKit|WKWebView|WebView\(|WebPage\(')
locks=0
for lock in 'PreviewWebView\(frame: \.zero, configuration: page\.configuration\(rules: rules\)\)' \
  'setURLSchemeHandler\(self, forURLScheme: HTMLPreview\.scheme\)' \
  'content\.add\(rules\)' \
  'httpCONNECTProxy: \.hostPort\(host: \.ipv4\(\.loopback\)' \
  'proxy\.allowFailover = false' \
  'store\.proxyConfigurations = \[proxy\]' \
  'WKWebsiteDataStore\.nonPersistent\(\)' \
  'source: HTMLPreview\.startScript, injectionTime: \.atDocumentStart, forMainFrameOnly: false' \
  'setValue\(false, forKey: HTMLPreview\.peerConnectionPreference\)' \
  'responds\(to: NSSelectorFromString\(HTMLPreview\.peerConnectionSetter\)\)' \
  'isFraudulentWebsiteWarningEnabled = false' \
  'allowsLinkPreview = false' \
  'var headers = HTMLPreview\.headers' \
  'guard webView\?\.personJustActed == true else \{ return false \}' \
  'else if let rules = model\.rules'; do
  [ "$(count_in "$lock" "$HTML_VIEW")" -eq 1 ] && locks=$((locks + 1))
done
# One web view and one configuration, so the locks above are the ones it is made with.
[ "$(count_in 'PreviewWebView\(|WKWebView\(' "$HTML_VIEW")" -eq 1 ] && locks=$((locks + 1))
[ "$(count_in 'WKWebViewConfiguration\(' "$HTML_VIEW")" -eq 1 ] && locks=$((locks + 1))
rules_ok=0
for rule in '"url-filter":"\.\*"\},"action":\{"type":"block"' \
  '\[scheme, "data", "blob", "about"\]' \
  '"connect-src \\\(scheme\): data: blob:",$' \
  '"default-src \\\(scheme\): data: blob: '"'unsafe-inline' 'unsafe-eval'"'",$' \
  '"form-action '"'none'"'",$' \
  '"base-uri \\\(scheme\):",$' \
  '"X-DNS-Prefetch-Control": "off"' \
  '"RTCPeerConnection"' \
  'static let peerConnectionPreference = "peerConnectionEnabled"$'; do
  [ "$(count_in "$rule" "$HTML_RULES")" -eq 1 ] && rules_ok=$((rules_ok + 1))
done
# And no other directive in the policy than the four pinned.
[ "$(grep -A6 'static let contentSecurityPolicy = \[' "$HTML_RULES" | grep -c '^    "')" -eq 4 ] \
  && rules_ok=$((rules_ok + 1))
[ "$web_views" = "$HTML_VIEW" ] && [ "$locks" -eq 17 ] && [ "$rules_ok" -eq 10 ] \
  && pass "one web view, the HTML preview, with its four locks: own scheme, content blocker, dead proxy, no WebRTC" \
  || fail "WebKit used in: $(echo ${web_views:-nothing}) (expected $HTML_VIEW only); locks in its configuration $locks/17; rules and policy $rules_ok/10"

# Exactly five entitlements, from one file `make sign` applies to the app alone. Three for
# settings sync: its identity, its team and the iCloud key-value store (docs/icloud-sync.md;
# Bastion's precedent). Two for voice (docs/voice.md): the microphone, and the app group of
# the speech models' folder shared with the person's other apps. No sandbox, no keychain
# group, no iCloud Drive, nothing that opens a connection: the store is synced by macOS, not
# by Drakar, and the shared folder is a folder. A file that cannot be read has not been
# checked, so it fails.
#
# The project names one file for the Mac, on the Drakar target's Debug configuration alone:
# Drakar-Debug.entitlements, the microphone and nothing else, so a Debug build can dictate
# (Debug runs with the hardened runtime, which hands an app without the key silence). It
# never reaches a release: `make sign` applies Drakar.entitlements. Xcode's Release builds of
# the Mac app name none.
#
# Drakar for iPhone's targets name their own files, which never reach the Mac bundle: the
# app's holds its push environment and the Keychain group it shares with its notification
# extension, the extension's that group alone. Only those targets' configurations may name
# them.
SIGNED_ENTITLEMENTS="com.apple.application-identifier=75QE9PRT3V.io.mgcrea.Drakar com.apple.developer.team-identifier=75QE9PRT3V com.apple.developer.ubiquity-kvstore-identifier=75QE9PRT3V.io.mgcrea.Drakar com.apple.security.application-groups=['group.io.mgcrea.audio-models'] com.apple.security.device.audio-input=True"
DEBUG_ENTITLEMENTS_HELD='com.apple.security.device.audio-input=True'
NOTIFICATIONS_ENTITLEMENTS_HELD="keychain-access-groups=['\$(AppIdentifierPrefix)io.mgcrea.Drakar.mobile.shared']"
MOBILE_ENTITLEMENTS_HELD="aps-environment=development $NOTIFICATIONS_ENTITLEMENTS_HELD"
# Each configuration naming a file: the file, the bundle id, the SDK, the configuration.
EXPECTED_NAMED='Drakar-Debug.entitlements io.mgcrea.Drakar macosx Debug
DrakarMobile/DrakarMobile.entitlements io.mgcrea.Drakar.mobile iphoneos Debug
DrakarMobile/DrakarMobile.entitlements io.mgcrea.Drakar.mobile iphoneos Release
DrakarNotifications/DrakarNotifications.entitlements io.mgcrea.Drakar.mobile.notifications iphoneos Debug
DrakarNotifications/DrakarNotifications.entitlements io.mgcrea.Drakar.mobile.notifications iphoneos Release'
# The keys alone, as codesign shows them on the signed executable (read in Bundle below).
SIGNED_KEYS='com.apple.application-identifier com.apple.developer.team-identifier com.apple.developer.ubiquity-kvstore-identifier com.apple.security.application-groups com.apple.security.device.audio-input'
project=apps/apple/Drakar.xcodeproj/project.pbxproj
entitlements=apps/apple/Drakar.entitlements
debug_entitlements=apps/apple/Drakar-Debug.entitlements
mobile_entitlements=apps/apple/DrakarMobile/DrakarMobile.entitlements
notifications_entitlements=apps/apple/DrakarNotifications/DrakarNotifications.entitlements
others=$(find apps/apple \( -name .build -o -name Vendor \) -prune -o -name '*.entitlements' -print | grep -vx -e "$entitlements" -e "$debug_entitlements" -e "$mobile_entitlements" -e "$notifications_entitlements")
# Every configuration naming an entitlements file: the file (unquoted), the bundle id, the
# SDK and the configuration's name.
named=$(python3 -c 'import re,sys
text=open(sys.argv[1]).read()
for block, name in re.findall(r"isa = XCBuildConfiguration;\s*buildSettings = \{(.*?)\n\t\t\t\};\s*name = ([^;]+);", text, re.S):
    m=re.search(r"CODE_SIGN_ENTITLEMENTS = ([^;]+);", block)
    if not m: continue
    bid=re.search(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", block)
    sdk=re.search(r"SDKROOT = ([^;]+);", block)
    print(m.group(1).strip("\""), bid.group(1) if bid else "-", sdk.group(1) if sdk else "-", name.strip("\""))' "$project" 2>/dev/null | LC_ALL=C sort -u)
if [ ! -f "$project" ]; then
  fail "no $project to read"
elif [ -n "$others" ] || [ "$named" != "$EXPECTED_NAMED" ]; then
  fail "entitlements beyond the Mac's file, its Debug one and the iPhone app's and extension's: named '$(echo ${named:-none})' (expected only $(echo $EXPECTED_NAMED)) $others"
else
  held=$(python3 -c 'import plistlib,sys
d=plistlib.load(open(sys.argv[1],"rb"))
print(" ".join(f"{k}={d[k]}" for k in sorted(d)))' "$entitlements" 2>/dev/null)
  debug_held=$(python3 -c 'import plistlib,sys
d=plistlib.load(open(sys.argv[1],"rb"))
print(" ".join(f"{k}={d[k]}" for k in sorted(d)))' "$debug_entitlements" 2>/dev/null)
  mobile_held=$(python3 -c 'import plistlib,sys
d=plistlib.load(open(sys.argv[1],"rb"))
print(" ".join(f"{k}={d[k]}" for k in sorted(d)))' "$mobile_entitlements" 2>/dev/null)
  notifications_held=$(python3 -c 'import plistlib,sys
d=plistlib.load(open(sys.argv[1],"rb"))
print(" ".join(f"{k}={d[k]}" for k in sorted(d)))' "$notifications_entitlements" 2>/dev/null)
  [ "$held" = "$SIGNED_ENTITLEMENTS" ] && [ "$debug_held" = "$DEBUG_ENTITLEMENTS_HELD" ] \
    && [ "$mobile_held" = "$MOBILE_ENTITLEMENTS_HELD" ] \
    && [ "$notifications_held" = "$NOTIFICATIONS_ENTITLEMENTS_HELD" ] \
    && pass "the Mac's five entitlements (three for sync, two for voice); its Debug build's microphone alone, the only file the project names for it; the iPhone app's push environment and Keychain group; its extension's Keychain group alone" \
    || fail "$entitlements holds '${held:-nothing readable}', $debug_entitlements '${debug_held:-nothing readable}', $mobile_entitlements '${mobile_held:-nothing readable}', $notifications_entitlements '${notifications_held:-nothing readable}'"
fi

# ─── Bundle ──────────────────────────────────────────────────────────────────
# Armada's binary sweep: `nm -u` and `otool -L` over every Mach-O in the bundle, against
# networking that no local path needs, with each exception a named row below.
#
# What it does NOT deny, deliberately: `socket`, `bind`, `connect`, `listen`. The session
# host's Unix socket shares those syscalls with anything that reaches the internet, so they
# could never be the test; the address family is, and "Sources" above asserts it (no
# AF_INET, exactly one AF_UNIX). Nor the IDE bridge's NWListener, which "Sources" pins to
# one, on 127.0.0.1, token-gated; here it is the one row for Drakar's own executable.
#
# Since the MCP server, Drakar's executable also carries swift-mcp-kit's LoopbackListener,
# linked in statically: an AF_INET socket bound to 127.0.0.1, through the same BSD calls,
# and the Keychain through Security. Neither is denied below, so it needs no row: measured
# 2026-11-07 on an unsigned `make -C apps/apple build-release`, Drakar's hits were still the
# Network.framework link and nothing else. "Sources" pins where it is made and that it
# starts switched off. Its address is a constant in the kit (INADDR_LOOPBACK, in
# MCPKitLoopback's LoopbackListener.swift), and --running checks the live one.

# High-level networking only. Every one of these implies an intent no local path has:
# loading a URL, resolving a name, negotiating TLS.
#
# DIVERGES from armada: the last three alternatives are Network.framework's outgoing
# Swift API, its NWConnection initialisers (`…cfC`/`…cfc` after a lowercase argument
# label; `NWConnection.ContentContext`'s is a nested type, upper case, and is not one),
# NWBrowser and NWConnectionGroup. Armada links no Network.framework of its own, so its
# list stops at the C API (`_nw_`). Drakar's executable has to link it, for the listener,
# and a pardon for the link without these would be a pardon for the whole framework.
DENY='URLSession|URLConnection|URLRequest|URLDownload|^_nw_|_CFHTTP|_CFURLRequest|CFReadStreamCreateForHTTP|_getaddrinfo|_gethostby|_res_9_|_SSLHandshake|_SSLCreateContext|_curl_'
DENY="$DENY"'|^_\$s7Network12NWConnectionC[0-9]+[a-z][A-Za-z0-9_]*cf[Cc]$|^_\$s7Network9NWBrowserC|^_\$s7Network17NWConnectionGroupC'

# The exceptions, in one place. Adding a line here is the whole decision, and it is a
# diff a stranger can read.
#
# Measured 2026-10-28 against the Release bundle `make bundle ALLOW_PLACEHOLDER_KEYS=1`
# builds (Sparkle 2.9.6, universal), with both rows empty, by:
#
#   find "$app/Contents" -type f | while read -r f; do
#     case "$(file -b "$f")" in *Mach-O*)
#       echo "== $f"
#       { nm -u "$f" | grep -E "$DENY"; otool -L "$f" | grep -E 'CFNetwork|/Network\.framework'; } |
#         sed 's/^[[:space:]]*//; s/ (compatibility version.*//' | sort -u ;;
#     esac
#   done
#
# which found five Mach-Os and hits in two: Sparkle's framework binary, exactly the three
# classes below, and Drakar's executable, exactly the Network.framework link. Sparkle's
# Autoupdate and Updater.app, and DrakarHost, have none, so they have no row and are swept
# like any other binary: a network symbol in one of them fails.

# Sparkle is the update checker: one of the things in this bundle that open a connection to
# the internet, the others being the CLI version check and the iPhone relay in Drakar's own
# executable (its row, below) and the Parakeet download in the voice framework (its row,
# after). Sparkle is not even constructed until you say yes to update checks or press
# Check Now (Services/Updates.swift, UpdateController), and the claim above admits it.
SPARKLE_BIN='Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle'

# And exactly which symbols it has: the three cupertino measured and armada carries,
# measured again here, one per line. Exact both ways. A Sparkle that starts resolving
# names itself, negotiates TLS by hand or links CFNetwork directly fails this row rather
# than inheriting the allowance the previous version earned; and a row that no longer
# sees what it allows fails as stale, which is also what an `nm` that read nothing looks
# like.
#
# DIVERGES from armada, whose regex is a ceiling: a Sparkle with none of the three passed
# there, and so did a sweep whose tools printed nothing at all.
SPARKLE_ALLOWED=$(
  cat <<'SYMBOLS'
_OBJC_CLASS_$_NSMutableURLRequest
_OBJC_CLASS_$_NSURLSession
_OBJC_CLASS_$_NSURLSessionConfiguration
SYMBOLS
)

# Set to 0 for a deliberately Sparkle-free build. Left at 1, a bundle that has lost
# Sparkle is a failure rather than a quiet pass: see the stale-allowance check below.
SPARKLE_EXPECTED="${SPARKLE_EXPECTED:-1}"

# The second row. DIVERGES from armada, which has no row for its own executable: Drakar's
# links Network.framework, for the IDE bridge's NWListener, and loads URLs in one place,
# Settings › Agents' CLI version check (Services/CLIUpdates.swift: one URLRequest, one
# `URLSession.shared.data(for:)`), which "Sources" pins to CLIRelease's three addresses.
# The link line, its version numbers dropped (they move with the OS), and those symbols:
# an outgoing NWConnection, a name lookup, TLS by hand or a second way of loading a URL
# in Drakar itself still fails. Exact both ways too, so an `otool` that read nothing
# fails here.
#
# The URL symbols measured 2026-11-28 on an unsigned `make -C apps/apple build-release`
# (Xcode with Swift 6.4, universal): the async `data(for:delegate:)` and its async
# function pointer, URLRequest's initialiser, metadata and timeoutInterval setter, and
# NSURLSession's class. CI's older Swift could mangle one differently: then release-app
# fails at "Verify the artifact", before anything is uploaded, and this row is measured
# again there.
#
# Drakar for iPhone's relay connection (Remote/RelayConnection.swift, which "Sources" pins
# to one WebSocket) added, measured 2026-11-30 the same way: its request's header setter,
# metadata descriptor and bridge to NSURLRequest, the WebSocket task's send and receive and
# its Message type, and NSURLSessionConfiguration's class (`.ephemeral`).
#
# The HTML preview (Views/HTMLPreviewView.swift) added, measured 2026-12-13 the same way:
# URLRequest's `url` getter and its bridge from NSURLRequest, with which it reads the address
# of a load WebKit hands its scheme handler or a navigation it decides. They read a request;
# they load nothing. WebKit's own loading runs in its networking process, which "Sources"
# and "Running app" watch.
DRAKAR_BIN='Contents/MacOS/Drakar'
DRAKAR_ALLOWED=$(
  cat <<'SYMBOLS'
/System/Library/Frameworks/Network.framework/Versions/A/Network
_$s10Foundation10URLRequestV15timeoutIntervalSdvs
_$s10Foundation10URLRequestV19_bridgeToObjectiveCSo12NSURLRequestCyF
_$s10Foundation10URLRequestV36_unconditionallyBridgeFromObjectiveCyACSo12NSURLRequestCSgFZ
_$s10Foundation10URLRequestV3url11cachePolicy15timeoutIntervalAcA3URLV_So017NSURLRequestCacheE0VSdtcfC
_$s10Foundation10URLRequestV3urlAA3URLVSgvg
_$s10Foundation10URLRequestV8setValue_18forHTTPHeaderFieldySSSg_SStF
_$s10Foundation10URLRequestVMa
_$s10Foundation10URLRequestVMn
_$sSo12NSURLSessionC10FoundationE4data3for8delegateAC4DataV_So13NSURLResponseCtAC10URLRequestV_So0A12TaskDelegate_pSgtYaKF
_$sSo12NSURLSessionC10FoundationE4data3for8delegateAC4DataV_So13NSURLResponseCtAC10URLRequestV_So0A12TaskDelegate_pSgtYaKFTu
_$sSo25NSURLSessionWebSocketTaskC10FoundationE4send_17completionHandleryAbCE7MessageO_ys5Error_pSgctF
_$sSo25NSURLSessionWebSocketTaskC10FoundationE7MessageO4datayAeC4DataVcAEmFWC
_$sSo25NSURLSessionWebSocketTaskC10FoundationE7MessageOMa
_$sSo25NSURLSessionWebSocketTaskC10FoundationE7MessageOMn
_$sSo25NSURLSessionWebSocketTaskC10FoundationE7receive17completionHandleryys6ResultOyAbCE7MessageOs5Error_pGc_tF
_OBJC_CLASS_$_NSURLSession
_OBJC_CLASS_$_NSURLSessionConfiguration
SYMBOLS
)

# The third row: voice, one dynamic framework (apps/apple/Packages/DrakarVoice) so the speech
# kit's URL loading sits in a Mach-O of its own and Drakar's row above stays as it was.
# It downloads Parakeet when the person presses Download in Settings › Voice, and only then:
# swift-audio-models' fetcher, an ephemeral session (no cookies, no cache, no credentials,
# no proxy from the environment, no Authorization header), HTTPS only, each redirect checked
# against huggingface.co and the hosts under hf.co, every file at a pinned commit and checked
# on arrival. FluidAudio is linked in too, and carries a downloader of its own that the
# framework never asks to download. `_getaddrinfo` is not the fetcher's: Armada's ArmadaSpeech,
# which links the same FluidAudio, traced it to FluidAudio's Rust text normalizer. Apple's speech model is downloaded by
# macOS itself, through a system service, not from this process.
#
# Measured 2026-12-18 with the recipe above on an unsigned `make -C apps/apple build-release`
# (swift-audio-models 532eac4). Exact both ways, like the others: a framework that starts
# loading URLs some other way, or links Network.framework, fails here.
VOICE_BIN='Contents/Frameworks/DrakarVoice.framework/Versions/A/DrakarVoice'
VOICE_ALLOWED=$(
  cat <<'SYMBOLS'
/System/Library/Frameworks/CFNetwork.framework/Versions/A/CFNetwork
_OBJC_CLASS_$_NSURLSession
_OBJC_CLASS_$_NSURLSessionConfiguration
_getaddrinfo
SYMBOLS
)

FEED_URL='https://drakar.mgcrea.io/appcast.xml'

# Every Mach-O in the bundle, FOUND rather than listed: a framework or helper that nobody
# remembered to add to a hand-written list is precisely what this gate exists to catch.
mach_o_paths() {
  find "$1/Contents" -type f -print0 2>/dev/null |
    while IFS= read -r -d '' f; do
      case "$(file -b "$f" 2>/dev/null)" in
        *Mach-O*) printf '%s\n' "${f#"$1/"}" ;;
      esac
    done | LC_ALL=C sort
}

# The hits for one binary, or, when `nm` or `otool` could not read it, the tool's first
# line of complaint and a non-zero status. Without the status an unreadable binary and a
# clean one print the same nothing, and on a Mac without the Command Line Tools every
# binary would pass. sort -u because nm lists undefined symbols once per architecture
# slice, and a universal binary would otherwise report every hit twice.
scan() {
  syms=$(nm -u "$1" 2>/dev/null) || { echo "nm -u: $(nm -u "$1" 2>&1 >/dev/null | head -1)"; return 1; }
  libs=$(otool -L "$1" 2>/dev/null) || { echo "otool -L: $(otool -L "$1" 2>&1 >/dev/null | head -1)"; return 1; }
  {
    printf '%s\n' "$syms" | grep -E "$DENY"
    printf '%s\n' "$libs" | grep -E 'CFNetwork|/Network\.framework'
  } | sed 's/^[[:space:]]*//; s/ (compatibility version.*//' | grep -v '^$' | sort -u
  return 0
}

# The lines of $1 that are not lines of $2, exactly. An empty $2 holds nothing, so all of
# $1 comes back: `grep -F` with an empty pattern would match every line instead.
lines_not_in() {
  if [ -z "$2" ]; then
    printf '%s\n' "$1" | grep -v '^$'
  else
    printf '%s\n' "$1" | grep -v '^$' | grep -vxF "$2"
  fi
}

if [ -n "$app" ]; then
  echo "Bundle"
  if [ ! -d "$app/Contents" ]; then
    fail "no bundle at $app (make bundle builds one)"
  else
    paths=$(mach_o_paths "$app")
    binaries=$(printf '%s\n' "$paths" | grep -c .)
    saw_sparkle=0
    saw_drakar=0
    saw_voice=0
    printf '%s\n' "$paths" | grep -xF "$SPARKLE_BIN" >/dev/null && saw_sparkle=1
    printf '%s\n' "$paths" | grep -xF "$DRAKAR_BIN" >/dev/null && saw_drakar=1
    printf '%s\n' "$paths" | grep -xF "$VOICE_BIN" >/dev/null && saw_voice=1

    # A gate that passed having swept nothing is not a gate: no Mach-O means no build.
    [ "$binaries" -gt 0 ] || fail "no Mach-O found under $app"

    # A pardon that outlives the thing it pardons is a hole waiting for whatever lands at
    # that path next. If Sparkle is ever dropped, the allowance has to go with it, and the
    # way to guarantee that is to fail until it does. Drakar's own executable has no
    # switch: a bundle without it is not Drakar.
    if [ "$SPARKLE_EXPECTED" = 1 ] && [ "$saw_sparkle" -eq 0 ]; then
      fail "$SPARKLE_BIN: the allowance names a binary this bundle does not contain"
    fi
    [ "$saw_drakar" -eq 1 ] || fail "$DRAKAR_BIN: not in this bundle"
    # No switch for voice either: a bundle without its framework is not this Drakar, and its
    # allowance would wait for whatever lands at that path next.
    [ "$saw_voice" -eq 1 ] || fail "$VOICE_BIN: the allowance names a binary this bundle does not contain"

    # The tools, tried once on a binary every Mac has, before anything is read with them.
    # On a Mac without the Command Line Tools, `nm` and `otool` are shims that print
    # "xcrun: error: invalid active developer path" and exit non-zero; read with 2>/dev/null
    # they would say every binary was clean.
    probe=/bin/ls
    if nm -u "$probe" 2>/dev/null | grep '^_' >/dev/null \
      && otool -L "$probe" 2>/dev/null | grep 'libSystem' >/dev/null; then
      tools=1
    else
      tools=0
      fail "nm and otool cannot read $probe ($( { nm -u "$probe" || otool -L "$probe"; } 2>&1 >/dev/null | head -1)): install the Command Line Tools (xcode-select --install); the sweep was not run"
    fi

    if [ "$tools" -eq 1 ]; then while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      if ! hits=$(scan "$app/$rel"); then
        fail "$rel could not be read, so it was not checked: $hits"
        continue
      fi
      # The allowance is exact, not a blanket pardon for a path, and not a ceiling either.
      case "$rel" in
        "$SPARKLE_BIN")
          allowed=$SPARKLE_ALLOWED
          what="reaches the network: Sparkle's updates, once you said yes" ;;
        "$DRAKAR_BIN")
          allowed=$DRAKAR_ALLOWED
          what="links Network.framework for the loopback listener, and loads URLs only for the CLI version check" ;;
        "$VOICE_BIN")
          allowed=$VOICE_ALLOWED
          what="downloads Parakeet on explicit request" ;;
        *)
          allowed=""
          what="" ;;
      esac
      unexpected=$(lines_not_in "$hits" "$allowed")
      stale=$(lines_not_in "$allowed" "$hits")
      if [ -n "$unexpected" ]; then
        n=$(printf '%s\n' "$unexpected" | wc -l | tr -d ' ')
        fail "$rel reaches the network ($n symbol(s)):"
        printf '%s\n' "$unexpected" | head -8 | sed 's/^/          /'
        [ "$n" -gt 8 ] && printf '          … and %s more\n' "$((n - 8))"
      elif [ -n "$stale" ]; then
        fail "$rel no longer has what its allowance names (a stale row, or a tool that read nothing):"
        printf '%s\n' "$stale" | sed 's/^/          /'
      elif [ -n "$what" ]; then
        pass "$rel $what"
      else
        pass "$rel: no URL loading, no DNS, no TLS"
      fi
    done <<EOF
$paths
EOF
    fi

    # The sweep says the capability exists. These say it is switched off and points where
    # the claim says, which turns "once you said yes" from a promise in a settings pane into
    # something the release refuses to ship without.
    if [ "$saw_sparkle" -eq 1 ]; then
      plist="$app/Contents/Info.plist"
      # Absent is not the same as false: an ABSENT SUEnableAutomaticChecks is what makes
      # Sparkle ask on its own, in its own words, which the consent card on Home replaces;
      # an ABSENT SUAllowsAutomaticUpdates leaves Sparkle's update window offering to
      # download and install updates automatically, which SECURITY.md says it never does.
      for pair in SUEnableAutomaticChecks=false SUAutomaticallyUpdate=false \
        SUAllowsAutomaticUpdates=false SUSendProfileInfo=false "SUFeedURL=$FEED_URL"; do
        key=${pair%%=*}
        want=${pair#*=}
        got=$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null)
        [ "$got" = "$want" ] && pass "$key is $want" || fail "$key is ${got:-absent}, must be $want"
      done
      # DIVERGES from armada: SUPublicEDKey's shape is not asserted here. It is about which
      # update Sparkle trusts, not whether Drakar reaches the network, and `make sign`
      # already refuses a bundle without a real one (ALLOW_PLACEHOLDER_KEYS=1 aside, the
      # rehearsal this audit also has to read).

      # Sandbox-only, and Drakar is not sandboxed. Stripped by `make sparkle` because each
      # one is another binary that would need pardoning here.
      [ -d "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" ] \
        && fail "Sparkle's sandbox-only XPC services ship" || pass "Sparkle's XPC services stripped"
    fi

    # DIVERGES from armada, whose one entitlement is the microphone: Drakar's executable
    # carries exactly the five settings sync and voice need, with the profile that validates
    # them embedded, and every other Mach-O none, the voice framework included (Bastion's precedent; `make sign` applies the
    # one file to the app alone). A build signed without the profile (Apple Development)
    # carries none. Read off every Mach-O found, not just the app, since a helper's
    # signature grants its own. An unsigned binary has none to show, which reads as none
    # (the hardened-runtime check below fails it); any other error from codesign is a
    # signature that was not read, and fails.
    if [ -f "$app/Contents/embedded.provisionprofile" ]; then app_keys=$SIGNED_KEYS; else app_keys=; fi
    #
    # And the hardened runtime, on every one: `make sign` passes `--options runtime`, and
    # SECURITY.md says it ships on. Not in armada's audit, which leaves it to its sign step.
    granted=0
    unread=0
    hardened=0
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      if out=$(codesign -d --entitlements - --xml "$app/$rel" 2>&1); then
        keys=$(printf '%s\n' "$out" | grep -o '<key>[^<]*</key>')
        want=
        [ "$rel" = "$DRAKAR_BIN" ] && want=$app_keys
        got=$(printf '%s\n' "$keys" | sed 's/<[^>]*>//g' | grep . | sort | tr '\n' ' ' | sed 's/ $//')
        if [ "$got" != "$want" ]; then
          granted=$((granted + 1))
          fail "$rel carries entitlements other than ${want:-none}:"
          printf '%s\n' "$keys" | sed 's/^/          /'
        fi
      else
        case "$out" in
          *"not signed at all"*) ;;
          *)
            unread=$((unread + 1))
            fail "$rel: codesign could not read its entitlements: $(printf '%s\n' "$out" | tail -1)" ;;
        esac
      fi
      # Read whole, then matched: `codesign | grep -q` under pipefail reads as a failure
      # whenever grep stops early and codesign takes the SIGPIPE.
      info=$(codesign -dv "$app/$rel" 2>&1)
      if printf '%s\n' "$info" | grep -E 'flags=0x[0-9a-f]*\([^)]*runtime' >/dev/null; then
        hardened=$((hardened + 1))
      else
        fail "$rel is not signed with the hardened runtime"
      fi
    done <<EOF
$paths
EOF
    [ "$granted" -eq 0 ] && [ "$unread" -eq 0 ] && [ "$binaries" -gt 0 ] \
      && pass "entitlements: ${app_keys:-none} on Drakar, none on anything else"
    [ "$hardened" -gt 0 ] && [ "$hardened" -eq "$binaries" ] \
      && pass "hardened runtime on all $hardened"
  fi
fi

if [ "$running" -eq 1 ]; then
  echo "Running app"
  pid=$(pgrep -x Drakar | head -1)
  if [ -z "$pid" ]; then
    fail "Drakar is not running"
  else
    locks=$(grep -l '"ideName":"Drakar"' "$HOME"/.claude/ide/*.lock "$HOME"/.claude-*/ide/*.lock 2>/dev/null \
      | while read -r f; do grep -q "\"pid\":$pid[,}]" "$f" && echo "$f"; done)

    listening=$(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR > 1 {print $9}')
    if [ -z "$listening" ]; then
      fail "no listening socket (is a session window open, or the scope set to Never?)"
    else
      bad=$(printf '%s\n' "$listening" | grep -v '^127\.0\.0\.1:' | wc -l | tr -d ' ')
      [ "$bad" -eq 0 ] && pass "listening only on 127.0.0.1 ($listening)" \
        || fail "listening beyond loopback: $listening"

      # Beyond the IDE bridge's port, which its lock files name, the one listener allowed is
      # the MCP server's: on the port Settings › MCP Server stored, or, with none stored, a
      # build's default (8811 Release, 8812 a copy run from Xcode; both builds share the
      # preferences, so which one runs cannot be told from them).
      ide_ports=$(for f in $locks; do basename "$f" .lock; done | LC_ALL=C sort -u)
      ports=$(printf '%s\n' "$listening" | sed 's/.*://' | LC_ALL=C sort -u)
      extra=$(lines_not_in "$ports" "$ide_ports")
      mcp_port=$(defaults read io.mgcrea.Drakar drakar.mcp.port 2>/dev/null)
      want=${mcp_port:-8811 8812}
      stray=$(lines_not_in "$extra" "$(printf '%s\n' $want)")
      if [ -z "$extra" ]; then
        pass "no listener beyond the IDE bridge's (no MCP server running)"
      elif [ "$(printf '%s\n' "$extra" | grep -c .)" -eq 1 ] && [ -z "$stray" ]; then
        pass "one more listener, the MCP server's, on its port ($extra)"
      else
        fail "listening on $(echo $extra) beyond the IDE bridge's port; the MCP server may take only ${mcp_port:-8811 or 8812}"
      fi
    fi

    if [ -z "$locks" ]; then
      fail "no lock file for pid $pid"
    else
      for f in $locks; do
        mode=$(perl -e 'printf "%o", (stat shift)[2] & 07777' "$f")
        dmode=$(perl -e 'printf "%o", (stat shift)[2] & 07777' "$(dirname "$f")")
        # The token's secrecy is the file's 0600. The folder may predate Drakar (another
        # editor or the CLI made it, often 0755) and is left as it is; what it must not be
        # is writable by anyone else, who could then swap a lock file.
        others_write=$(( 0$dmode & 022 ))
        [ "$mode" = 600 ] && [ "$others_write" -eq 0 ] \
          && pass "$f is 0600, in a folder only its owner can write ($dmode)" \
          || fail "$f is $mode in a $dmode folder"
      done
      lock=$(printf '%s\n' "$locks" | head -1)
      port=$(basename "$lock" .lock)
      token=$(perl -ne 'print $1 if /"authToken":"([^"]+)"/' "$lock")
      upgrade() {
        curl -s -o /dev/null -w '%{http_code}' --max-time 2 \
          -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
          -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H 'Sec-WebSocket-Protocol: mcp' \
          "$@" "http://127.0.0.1:$port/"
      }
      without=$(upgrade)
      wrong=$(upgrade -H 'x-claude-code-ide-authorization: not-the-token')
      with=$(upgrade -H "x-claude-code-ide-authorization: $token")
      [ "$without" != 101 ] && [ "$wrong" != 101 ] \
        && pass "upgrade refused without the token ($without) and with a wrong one ($wrong)" \
        || fail "upgrade accepted without the right token ($without, $wrong)"
      [ "$with" = 101 ] && pass "upgrade accepted with the token" \
        || fail "upgrade refused with the token ($with)"
    fi
  fi
fi

if [ "$running" -eq 1 ]; then
  echo "Session host"
  # Started on demand, so often not running; when it is, its socket must be the user's alone.
  socket="$HOME/Library/Application Support/io.mgcrea.Drakar/host/host-v1.sock"
  if [ ! -S "$socket" ]; then
    printf '  skip  no session host socket at %s\n' "$socket"
  else
    mode=$(perl -e 'printf "%o", (stat shift)[2] & 07777' "$socket")
    owner=$(perl -e 'print +(stat shift)[4]' "$socket")
    dmode=$(perl -e 'printf "%o", (stat shift)[2] & 07777' "$(dirname "$socket")")
    [ "$mode" = 600 ] && [ "$owner" = "$(id -u)" ] \
      && pass "session host socket is 0600 and the user's" \
      || fail "session host socket is $mode, owned by uid $owner"
    [ "$dmode" = 700 ] && pass "session host folder is 0700" \
      || fail "session host folder is $dmode"
  fi
  for host in $(pgrep -x DrakarHost); do
    network=$(lsof -nP -a -p "$host" -i 2>/dev/null | awk 'NR > 1' | wc -l | tr -d ' ')
    [ "$network" -eq 0 ] && pass "session host $host has no network socket" \
      || fail "session host $host has $network network socket(s)"
  done
fi

if [ "$running" -eq 1 ]; then
  echo "HTML preview"
  # WebKit's networking process for Drakar, made once a preview opens: launchd names the
  # application domain it runs in. It may hold loopback sockets (the dead proxy), nothing else.
  found=0
  for helper in $(pgrep -f 'com\.apple\.WebKit\.Networking$'); do
    launchctl print "pid/$helper" 2>/dev/null | grep -q 'name = application\.io\.mgcrea\.Drakar\.' \
      || continue
    found=1
    remote=$(lsof -nP -a -p "$helper" -i 2>/dev/null | awk 'NR > 1 {print $9}' \
      | grep -vE '^(127\.0\.0\.1|\[::1\]|localhost)(:|->)' | grep -vE -- '->(127\.0\.0\.1|\[::1\]):')
    [ -z "$remote" ] && pass "WebKit networking process $helper holds no socket beyond loopback" \
      || fail "WebKit networking process $helper reaches beyond loopback: $(echo $remote)"
  done
  [ "$found" -eq 1 ] || printf '  skip  no WebKit networking process of Drakar (no HTML preview opened)\n'
fi

# A gate that passes when it inspected nothing is not a gate.
[ "$checked" -gt 0 ] || { echo "nothing was checked"; exit 1; }
echo "$checked checked, $failures failed"
[ "$failures" -eq 0 ]
