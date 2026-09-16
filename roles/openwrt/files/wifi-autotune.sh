#!/bin/sh
# Automatic Wi-Fi txpower tuning based on retry/failure rate analysis

# Prevent sourcing
case "${0##*/}" in
    sh|-sh|ash|-ash|bash|-bash)
        echo "Error: This script must be executed as a standalone process, not sourced into the current shell."
        echo "Usage: wifi-autotune.sh [options]"
        return 1
        ;;
esac

lockfile="/var/run/wifi-autotune.lock"
if ! lock -n "$lockfile"; then
  echo "Another instance is already running. Please wait 30 seconds before retrying."
  exit 1
fi
trap 'lock -u "$lockfile"' EXIT INT TERM

# Build AP interface list from ubus (radio:ifname:section:band)
echo "Detecting wireless radios and AP interfaces..."
wireless_status=$(ubus call network.wireless status)

# Retrieve all radio device names and their AP interfaces
ap_list=""
for radio in $(uci show wireless | grep '=wifi-device$' | cut -d'.' -f2 | cut -d'=' -f1); do
    if ! echo "$wireless_status" | jsonfilter -e "@.${radio}" >/dev/null 2>&1; then
        continue
    fi
    band=$(uci -q get wireless.${radio}.band)
    [ "$band" != "2g" ] && [ "$band" != "5g" ] && [ "$band" != "6g" ] && continue

    for idx in $(seq 0 $(($(echo "$wireless_status" | jsonfilter -e "@.${radio}.interfaces[@]" | wc -l) - 1))); do
        mode=$(echo "$wireless_status" | jsonfilter -e "@.${radio}.interfaces[$idx].config.mode")

        if [ "$mode" = "ap" ]; then
            ifname=$(echo "$wireless_status" | jsonfilter -e "@.${radio}.interfaces[$idx].ifname")

            if [ -n "$ifname" ]; then
                # Append with space separator
                ap_list="${ap_list:+$ap_list }${radio}:${ifname}:${band}"
            fi
        fi
    done
done

if [ -z "$ap_list" ]; then
  echo "No AP interfaces found. Exiting..."
  exit 1
fi

echo "AP interfaces:"
for entry in $ap_list; do
  radio="${entry%%:*}"
  temp="${entry#*:}"
  ifname="${temp%%:*}"
  band="${temp##*:}"
  echo "  ${radio} -> ${ifname} (${band})"
done
echo ""

echo "Checking current txpower configuration..."
for entry in $ap_list; do
  radio="${entry%%:*}"
  temp="${entry#*:}"
  ifname="${temp%%:*}"
  band="${temp##*:}"
  cur_txpower=$(uci get wireless.${radio}.txpower 2>/dev/null)

  if [ -z "$cur_txpower" ]; then
    # Set default based on band
    case "$band" in
      2g) default_txpower=16 ;;
      5g) default_txpower=19 ;;
      6g) default_txpower=20 ;;
    esac

    echo "${radio} (${band}): txpower value not set, initializing to ${default_txpower} dBm"
    uci set wireless.${radio}.txpower="$default_txpower"
  else
    echo "${radio} (${band}): Current txpower = ${cur_txpower} dBm"
  fi
done

if [ -n "$(uci changes wireless)" ]; then
  uci commit wireless
  wifi reload
  echo "Initial configuration applied. Waiting 10s for Wi-Fi to stabilize..."

  # Visual progress bar for 10s wait
  printf "Waiting: [%10s]\r" ""
  for i in $(seq 1 10); do
    printf "Waiting: ["
    printf "%${i}s" "" | tr ' ' '#'
    printf "%$((10-i))s]\r" ""
    sleep 1
  done
  printf "Waiting: ["
  printf "%10s" "" | tr ' ' '#'
  printf "] Done\n"
fi
echo ""

# Aggregate statistics and adjust txpower per radio
for radio_band in $(echo "$ap_list" | tr ' ' '\n' | cut -d: -f1,3 | sort -u); do
  radio="${radio_band%%:*}"
  band="${radio_band##*:}"

  echo "Processing ${radio} (${band})"

  # Reuse current txpower (already fetched and initialized above)
  cur_txpower=$(uci get wireless.${radio}.txpower 2>/dev/null)
  echo "Current txpower: ${cur_txpower} dBm"

  # Check if any interface has connected stations
  total_sta=0
  for entry in $ap_list; do
    # Skip entries not matching current radio
    case "$entry" in
      ${radio}:*) ;;
      *) continue ;;
    esac
    ifname=$(echo "$entry" | cut -d: -f2)
    sta_cnt=$(iw dev "$ifname" station dump 2>/dev/null | grep -ic '^Station ')
    total_sta=$((total_sta + sta_cnt))
    echo "  ${ifname}: ${sta_cnt} station(s)"
  done

  if [ "$total_sta" -eq 0 ]; then
    echo "Total stations: ${total_sta}. Skipping..."
    echo ""
    continue
  fi

  echo "Total stations: ${total_sta}"
  echo ""

  echo "Collecting aggregated statistics (30s sampling period)..."

  # Sample 1: Aggregate from all interfaces
  tx1_total=0
  fa1_total=0
  re1_total=0

  for entry in $ap_list; do
    case "$entry" in
      ${radio}:*) ;;
      *) continue ;;
    esac
    ifname=$(echo "$entry" | cut -d: -f2)
    stats=$(iw dev "$ifname" station dump 2>/dev/null | awk '
      /tx packets:/{tx+=$3}
      /tx failed:/{fa+=$3}
      /tx retries:/{re+=$3}
      END{print tx,fa,re}
    ')
    read tx1 fa1 re1 <<STATS
$stats
STATS
    tx1_total=$((tx1_total + tx1))
    fa1_total=$((fa1_total + fa1))
    re1_total=$((re1_total + re1))
  done

  # Visual progress bar for 30s wait
  printf "Sampling: [%30s]\r" ""
  for i in $(seq 1 30); do
    printf "Sampling: ["
    printf "%${i}s" "" | tr ' ' '#'
    printf "%$((30-i))s]\r" ""
    sleep 1
  done
  printf "Sampling: ["
  printf "%30s" "" | tr ' ' '#'
  printf "] Done\n"

  # Sample 2: Aggregate from all interfaces
  tx2_total=0
  fa2_total=0
  re2_total=0

  for entry in $ap_list; do
    case "$entry" in
      ${radio}:*) ;;
      *) continue ;;
    esac
    ifname=$(echo "$entry" | cut -d: -f2)
    stats=$(iw dev "$ifname" station dump 2>/dev/null | awk '
      /tx packets:/{tx+=$3}
      /tx failed:/{fa+=$3}
      /tx retries:/{re+=$3}
      END{print tx,fa,re}
    ')
    read tx2 fa2 re2 <<STATS
$stats
STATS
    tx2_total=$((tx2_total + tx2))
    fa2_total=$((fa2_total + fa2))
    re2_total=$((re2_total + re2))
  done

  # Calculate deltas
  txd=$((tx2_total - tx1_total))
  fad=$((fa2_total - fa1_total))
  red=$((re2_total - re1_total))

  if [ "$txd" -le 0 ]; then
    echo "Insufficient traffic for analysis (tx_delta=${txd})"
    continue
  fi

  # Calculate failure rate (fr) and retry rate (rr)
  fr=$(awk "BEGIN{printf \"%.2f\", ($fad/$txd)*100}")
  rr=$(awk "BEGIN{printf \"%.2f\", ($red/$txd)*100}")

  echo "Aggregated statistics (30s period):"
  echo "  TX packets:  $txd"
  echo "  TX failed:   $fad (${fr}%)"
  echo "  TX retries:  $red (${rr}%)"

  case "$band" in
    2g) min_txpower=14; max_txpower=20 ;;
    5g) min_txpower=17; max_txpower=23 ;;
    6g) min_txpower=17; max_txpower=23 ;;
  esac

  # Tuning policy (conservative - reduce interference only):
  #   High RR (>10%) + High FR (>1%): Signal too weak -> increase power (exception)
  #   High RR (>8%)  + Low FR (<1%):  Interference    -> reduce power
  #   Low RR (<8%)   + Low FR (<1%):  Optimal         -> no change (no auto-increase)

  new_txpower="$cur_txpower"

  # Critical: High failure rate safety check
  if awk "BEGIN{exit !($fr > 1)}"; then
    echo "WARNING: High failure rate (${fr}%) detected - signal quality critical!"
    if awk "BEGIN{exit !($rr > 10)}"; then
      # High retry + high failure = signal too weak, need more power
      new_txpower=$((cur_txpower + 2))
      echo "Signal strength insufficient. Increasing txpower by 2 dB: ${cur_txpower} → ${new_txpower} dBm"
    elif awk "BEGIN{exit !($rr > 5)}"; then
      # High failure with moderate retry = possible interference + weak signal
      echo "Failure rate high with moderate retry rate (${rr}%). Reducing interference."
      new_txpower=$((cur_txpower - 1))
      echo "Reducing txpower by 1 dB: ${cur_txpower} → ${new_txpower} dBm"
    else
      # High failure with low retry = abnormal, maintain for further observation
      echo "Failure rate high but retry rate low (${rr}%). Maintaining for observation."
    fi
  elif awk "BEGIN{exit !($rr > 15)}"; then
    # Very high retry rate with low failure rate = too much power/interference
    new_txpower=$((cur_txpower - 2))
    echo "Retry rate (${rr}%) is very high (>15%)"
    echo "Reducing txpower by 2 dB: ${cur_txpower} → ${new_txpower} dBm"
  elif awk "BEGIN{exit !($rr > 8)}"; then
    # Moderate retry rate with low failure rate = slight interference
    new_txpower=$((cur_txpower - 1))
    echo "Retry rate (${rr}%) is moderate (8-15%)"
    echo "Reducing txpower by 1 dB: ${cur_txpower} → ${new_txpower} dBm"
  else
    # Optimal range: No automatic power increase to avoid positive feedback loop
    # Manual adjustment recommended if coverage expansion is needed
    echo "Retry rate (${rr}%) is optimal (<8%). No adjustment needed."
  fi

  [ "$new_txpower" -lt "$min_txpower" ] && new_txpower=$min_txpower
  [ "$new_txpower" -gt "$max_txpower" ] && new_txpower=$max_txpower

  if [ "$new_txpower" -ne "$cur_txpower" ]; then
    if [ "$new_txpower" -eq "$min_txpower" ] && [ "$cur_txpower" -le "$min_txpower" ]; then
      echo "Already at minimum txpower (${min_txpower} dBm). No change."
    elif [ "$new_txpower" -eq "$max_txpower" ] && [ "$cur_txpower" -ge "$max_txpower" ]; then
      echo "Already at maximum txpower (${max_txpower} dBm). No change."
    else
      uci set wireless.${radio}.txpower="$new_txpower"
      echo "Configuration updated."
    fi
  fi
done

if [ -n "$(uci changes wireless)" ]; then
  echo "Applying new Wi-Fi txpower configuration..."
  uci commit wireless
  wifi reload
  echo "Done."
else
  echo "Done."
fi
