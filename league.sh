#!/usr/bin/env bash
# league.sh - run the Football League Booking API and use it from the shell.
#
#   ./league.sh setup                 create .venv and install dependencies
#   ./league.sh serve [--reload]      start the API server
#   ./league.sh test [pytest args]    run the test suite
#
#   ./league.sh register EMAIL NAME PASSWORD
#   ./league.sh login EMAIL PASSWORD  (token is saved for later commands)
#   ./league.sh logout | me
#   ./league.sh leagues
#   ./league.sh teams LEAGUE
#   ./league.sh matches LEAGUE [--team ID] [--round N] [--upcoming] [--limit N]
#   ./league.sh standings LEAGUE
#   ./league.sh match ID
#   ./league.sh book ZONE_ID QUANTITY
#   ./league.sh bookings
#   ./league.sh booking REFERENCE
#   ./league.sh cancel REFERENCE
#
# Environment: LEAGUE_API (default http://localhost:8000),
#              LEAGUE_TOKEN_FILE (default ~/.league_token), RAW=1 prints raw JSON.

set -euo pipefail

API="${LEAGUE_API:-http://localhost:8000}"
TOKEN_FILE="${LEAGUE_TOKEN_FILE:-$HOME/.league_token}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENV="$ROOT/.venv"

die() { echo "error: $*" >&2; exit 1; }

usage() { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; }

python_bin() {
    if [[ -x "$VENV/bin/python" ]]; then echo "$VENV/bin/python"
    elif command -v python3 >/dev/null; then echo python3
    else die "python3 not found"; fi
}

need() { (( $2 >= $1 )) || die "missing arguments. usage: ./league.sh $3"; }

# ---------------------------------------------------------------- HTTP helpers

# api METHOD PATH [curl args...] -> prints body, exits non-zero on HTTP >= 400
api() {
    local method="$1" path="$2"; shift 2
    local auth=()
    [[ -s "$TOKEN_FILE" ]] && auth=(-H "Authorization: Bearer $(cat "$TOKEN_FILE")")
    local out code body
    out="$(curl -sS -X "$method" "${auth[@]}" -w $'\n%{http_code}' "$@" "$API$path")" \
        || die "cannot reach $API (is the server running? try: ./league.sh serve)"
    code="${out##*$'\n'}"
    body="${out%$'\n'*}"
    if (( code >= 400 )); then
        local msg
        msg="$(printf '%s' "$body" | "$(python_bin)" -c '
import json, sys
try:
    d = json.load(sys.stdin).get("detail")
    print(d if isinstance(d, str) else "; ".join(e.get("msg", str(e)) for e in d))
except Exception:
    pass
' 2>/dev/null || true)"
        die "HTTP $code${msg:+: $msg}"
    fi
    printf '%s' "$body"
}

api_json() { local m="$1" p="$2" data="$3"; api "$m" "$p" -H 'Content-Type: application/json' -d "$data"; }

# show VIEW: format JSON from stdin as a table (or raw with RAW=1)
show() {
    local data; data="$(cat)"
    [[ -n "$data" ]] || exit 1
    if [[ "${RAW:-0}" == 1 ]]; then printf '%s\n' "$data"; return; fi
    printf '%s' "$data" | "$(python_bin)" -c "$(cat <<'PY'
import json, sys
view, data = sys.argv[1], json.load(sys.stdin)

def won(n): return f"{n:,} KRW"
def ko(s): return s.replace("T", " ")[:16]
def fixture(m):
    score = f"{m['home_score']}-{m['away_score']}" if m["home_score"] is not None else "vs"
    return f"{m['home_team']['short_name']} {score} {m['away_team']['short_name']}"
def table(rows, headers):
    rows = [[str(c) for c in r] for r in rows]
    w = [max(len(h), *(len(r[i]) for r in rows)) if rows else len(h) for i, h in enumerate(headers)]
    print("  ".join(h.ljust(w[i]) for i, h in enumerate(headers)))
    print("  ".join("-" * x for x in w))
    for r in rows: print("  ".join(c.ljust(w[i]) for i, c in enumerate(r)))
    if not rows: print("(none)")

if view == "user":
    print(f"{data['name']} <{data['email']}> id={data['id']}" + (" [admin]" if data["is_admin"] else ""))
elif view == "leagues":
    table([[l["code"], l["name"], l["country"], l["season"]] for l in data], ["CODE", "LEAGUE", "COUNTRY", "SEASON"])
elif view == "teams":
    table([[t["id"], t["name"], t["short_name"], t["city"], t["home_stadium"]["name"]] for t in data],
          ["ID", "TEAM", "SHORT", "CITY", "STADIUM"])
elif view == "matches":
    table([[m["id"], m["round"], ko(m["kickoff"]), fixture(m), m["stadium"]["name"], m["status"]] for m in data],
          ["ID", "RD", "KICKOFF (UTC)", "MATCH", "STADIUM", "STATUS"])
elif view == "standings":
    table([[r["position"], r["team"]["name"], r["played"], r["won"], r["drawn"], r["lost"],
            r["goals_for"], r["goals_against"], r["goal_difference"], r["points"]] for r in data],
          ["#", "TEAM", "P", "W", "D", "L", "GF", "GA", "GD", "PTS"])
elif view == "match":
    m = data
    print(f"[{m['league_code']}] Round {m['round']}  #{m['id']}  {fixture(m)}")
    print(f"{ko(m['kickoff'])} UTC at {m['stadium']['name']}, {m['stadium']['city']}  ({m['status']})\n")
    table([[z["id"], z["name"], won(z["price"]), f"{z['available']:,} / {z['capacity']:,}"] for z in m["zones"]],
          ["ZONE", "NAME", "PRICE", "AVAILABLE"])
elif view == "booking":
    b = data
    print(f"{b['reference']}  {b['status'].upper()}")
    print(f"  match : #{b['match']['id']} {fixture(b['match'])}, {ko(b['match']['kickoff'])} UTC")
    print(f"  zone  : {b['zone']['name']} (id {b['zone']['id']})")
    print(f"  seats : {b['quantity']} x {won(b['unit_price'])} = {won(b['total_price'])}")
elif view == "bookings":
    table([[b["reference"], b["status"], fixture(b["match"]), ko(b["match"]["kickoff"]), b["zone"]["name"],
            b["quantity"], won(b["total_price"])] for b in data],
          ["REFERENCE", "STATUS", "MATCH", "KICKOFF (UTC)", "ZONE", "QTY", "TOTAL"])
PY
)" "$1"
}

json_str() { "$(python_bin)" -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }
is_int() { [[ "$1" =~ ^[0-9]+$ ]] || die "'$1' is not a number"; }

# ------------------------------------------------------------------- commands

cmd_setup() {
    command -v python3 >/dev/null || die "python3 not found"
    [[ -d "$VENV" ]] || python3 -m venv "$VENV"
    "$VENV/bin/pip" install -q -r "$ROOT/requirements-dev.txt"
    echo "Ready. Start the server with: ./league.sh serve"
}

cmd_serve() {
    [[ -x "$VENV/bin/uvicorn" ]] || die "dependencies not installed. run: ./league.sh setup"
    cd "$ROOT" && exec "$VENV/bin/uvicorn" app.main:app --host "${HOST:-127.0.0.1}" --port "${PORT:-8000}" "$@"
}

cmd_test() {
    [[ -x "$VENV/bin/pytest" ]] || die "dependencies not installed. run: ./league.sh setup"
    cd "$ROOT" && exec "$VENV/bin/pytest" "$@"
}

cmd_register() {
    need 3 "$#" "register EMAIL NAME PASSWORD"
    api_json POST /api/auth/register \
        "{\"email\":$(json_str "$1"),\"name\":$(json_str "$2"),\"password\":$(json_str "$3")}" | show user
}

cmd_login() {
    need 2 "$#" "login EMAIL PASSWORD"
    rm -f "$TOKEN_FILE"
    local token
    local resp token
    resp="$(api POST /api/auth/login --data-urlencode "username=$1" --data-urlencode "password=$2")" || exit 1
    token="$(printf '%s' "$resp" | "$(python_bin)" -c 'import json,sys; print(json.load(sys.stdin)["access_token"])')"
    (umask 077; printf '%s' "$token" > "$TOKEN_FILE")
    echo "Logged in as $1"
}

cmd_logout() { rm -f "$TOKEN_FILE"; echo "Logged out"; }
cmd_me() { api GET /api/auth/me | show user; }
cmd_leagues() { api GET /api/leagues | show leagues; }
cmd_teams() { need 1 "$#" "teams LEAGUE"; api GET "/api/leagues/$1/teams" | show teams; }
cmd_standings() { need 1 "$#" "standings LEAGUE"; api GET "/api/leagues/$1/standings" | show standings; }

cmd_matches() {
    need 1 "$#" "matches LEAGUE [--team ID] [--round N] [--upcoming] [--limit N]"
    local league="$1"; shift
    local q=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --team)     is_int "${2:-}"; q+=("team_id=$2"); shift 2 ;;
            --round)    is_int "${2:-}"; q+=("round=$2"); shift 2 ;;
            --limit)    is_int "${2:-}"; q+=("limit=$2"); shift 2 ;;
            --upcoming) q+=("upcoming=true"); shift ;;
            *) die "unknown option: $1" ;;
        esac
    done
    local qs; qs="$(IFS='&'; echo "${q[*]:-}")"
    api GET "/api/leagues/$league/matches${qs:+?$qs}" | show matches
}

cmd_match() { need 1 "$#" "match ID"; is_int "$1"; api GET "/api/matches/$1" | show match; }

cmd_book() {
    need 2 "$#" "book ZONE_ID QUANTITY"; is_int "$1"; is_int "$2"
    api_json POST /api/bookings "{\"zone_id\":$1,\"quantity\":$2}" | show booking
}

cmd_bookings() { api GET /api/bookings | show bookings; }
cmd_booking() { need 1 "$#" "booking REFERENCE"; api GET "/api/bookings/$1" | show booking; }
cmd_cancel() { need 1 "$#" "cancel REFERENCE"; api POST "/api/bookings/$1/cancel" | show booking; }

# ----------------------------------------------------------------------- main

[[ $# -gt 0 ]] || { usage; exit 1; }
cmd="$1"; shift
case "$cmd" in
    -h|--help|help) usage ;;
    setup|serve|test|register|login|logout|me|leagues|teams|matches|standings|match|book|bookings|booking|cancel)
        "cmd_$cmd" "$@" ;;
    *) echo "unknown command: $cmd" >&2; usage >&2; exit 1 ;;
esac
