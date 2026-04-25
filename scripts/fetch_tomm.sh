#!/usr/bin/env bash
# fetch_tomm.sh — pull data from a TOMM Booking Support widget API.
#
# Usage:
#   TOMM_TOKEN='4041-...' TOMM_ORIGIN='https://www.lekkernaarzee.nl' \
#       ./fetch_tomm.sh <command> [args]
#
# Commands:
#   metadata                                  account + accommodations + amenities
#   calendar  ACC FROM TILL [PAX]             daily availability
#   price     ACC ARRIVAL DEPARTURE [PAX]     full priced quote for a stay
#   arrivals  ACC FROM TILL [PAX]             valid arrival dates in a range
#   all       ACC FROM TILL [PAX]             metadata + calendar + price for next bookable arrival
#
# ACC      = accommodation id (e.g. 53211)
# FROM/TILL = YYYY-MM-DD
# PAX      = adult count (default 2)
#
# Output: pretty JSON on stdout. With `all`, also writes data/ files.
# Env: TOMM_TOKEN required. TOMM_ORIGIN defaults to https://www.lekkernaarzee.nl.
#      TOMM_HOST defaults to https://public.tommbookingsupport.nl.
#      TOMM_AGE_CATEGORY_ID defaults to 13446 (LekkerNaarZee "adult").

set -euo pipefail

: "${TOMM_TOKEN:?set TOMM_TOKEN to the data-token from the widget embed}"
: "${TOMM_HOST:=https://public.tommbookingsupport.nl}"
: "${TOMM_ORIGIN:=https://www.lekkernaarzee.nl}"
: "${TOMM_AGE_CATEGORY_ID:=13446}"

req() {
  local path=$1
  local query=${2:-}
  local url="${TOMM_HOST}${path}"
  [[ -n $query ]] && url="${url}?${query}"
  curl -sS --fail-with-body \
    -H "X-Api-Token: ${TOMM_TOKEN}" \
    -H "Origin: ${TOMM_ORIGIN}" \
    -H "Accept: application/json" \
    "$url"
}

age_param() {
  local pax=${1:-2}
  # URL-encoded: [{"id":<id>,"pax":<pax>}]
  printf 'age-category=%%5B%%7B%%22id%%22%%3A%s%%2C%%22pax%%22%%3A%s%%7D%%5D' \
    "$TOMM_AGE_CATEGORY_ID" "$pax"
}

cmd_metadata() {
  req /widget/metadata | jq .
}

cmd_calendar() {
  local acc=$1 from=$2 till=$3 pax=${4:-2}
  req /widget/calendar "accommodation=${acc}&date-from=${from}&date-till=${till}&validate-capacity=true&$(age_param "$pax")" | jq .
}

cmd_price() {
  local acc=$1 arr=$2 dep=$3 pax=${4:-2}
  req /widget/price "accommodation=${acc}&arrival-date=${arr}&departure-date=${dep}&$(age_param "$pax")" | jq .
}

cmd_arrivals() {
  local acc=$1 from=$2 till=$3 pax=${4:-2}
  req /widget/arrival-dates "accommodation=${acc}&date-from=${from}&date-till=${till}&validate-capacity=true&$(age_param "$pax")" | jq .
}

# Pull everything for a date window: metadata, calendar, and a priced quote
# for the first bookable arrival → next valid departure.
cmd_all() {
  local acc=$1 from=$2 till=$3 pax=${4:-2}
  local out_dir=${TOMM_OUT_DIR:-data}
  mkdir -p "$out_dir"

  echo "→ metadata"
  cmd_metadata > "$out_dir/metadata.json"

  echo "→ calendar $from..$till (acc=$acc, pax=$pax)"
  cmd_calendar "$acc" "$from" "$till" "$pax" > "$out_dir/calendar.json"

  # Find first arrival-day:true within the window from the calendar
  local arrival
  arrival=$(jq -r '.data | map(select(."arrival-day"==true)) | .[0].date // empty' "$out_dir/calendar.json")
  if [[ -z $arrival ]]; then
    echo "  (no bookable arrival in window — skipping price)"
    return 0
  fi

  # Walk forward to the first departure-day on or after arrival+1
  local departure
  departure=$(jq -r --arg a "$arrival" '
    .data
    | map(select(.date > $a and ."departure-day"==true))
    | .[0].date // empty
  ' "$out_dir/calendar.json")
  if [[ -z $departure ]]; then
    echo "  (no valid departure after $arrival in window — skipping price)"
    return 0
  fi

  echo "→ price $arrival → $departure"
  cmd_price "$acc" "$arrival" "$departure" "$pax" > "$out_dir/price.json"

  jq -n \
    --arg acc "$acc" --arg arr "$arrival" --arg dep "$departure" --argjson pax "$pax" \
    --slurpfile price "$out_dir/price.json" \
    '{accommodation:$acc, arrival:$arr, departure:$dep, pax:$pax,
      total:$price[0].data.total, costsOfStay:$price[0].data.costsOfStay,
      currency:$price[0].data.currency}' \
    > "$out_dir/summary.json"
  cat "$out_dir/summary.json"
}

main() {
  local sub=${1:-}
  shift || true
  case "$sub" in
    metadata) cmd_metadata "$@" ;;
    calendar) cmd_calendar "$@" ;;
    price)    cmd_price "$@" ;;
    arrivals) cmd_arrivals "$@" ;;
    all)      cmd_all "$@" ;;
    ""|-h|--help|help)
      sed -n '2,/^set -euo/p' "$0" | sed 's/^# \{0,1\}//' | head -n -2
      exit 0
      ;;
    *) echo "unknown command: $sub" >&2; exit 2 ;;
  esac
}

main "$@"
