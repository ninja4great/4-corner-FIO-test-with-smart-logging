#!/usr/bin/env bash
# fio_nvme_4corner_with_smart.sh
# 針對每顆 NVMe 裝置依序跑 1 分鐘：
#   1) SEQ WRITE  (128k,  iodepth=8,  numjobs=8)  -> GB/s
#   2) SEQ READ   (128k, iodepth=8,  numjobs=8)  -> GB/s
#   3) RAND WRITE (4k,   iodepth=32, numjobs=8)  -> IOPS
#   4) RAND READ  (4k,   iodepth=32, numjobs=8)  -> IOPS
# 同時記錄每顆 SSD 的 SMART 參數，以 Serial Number 分類歸檔
#
# 輸出：JSON + CSV（預設自動帶時間戳記檔名）+ SMART logs
#
# 用法：
#   sudo bash fio_nvme_4corner_with_smart.sh [--seconds 30] [--csv-out results.csv] [--smart-dir ./smart_logs] [--no-csv] [devices...]
#
# 需求：fio, nvme-cli, jq, lsblk, awk
set -euo pipefail

# ===== 預設參數 =====
SECONDS_PER_TEST=30
NOW="$(date +%Y%m%d_%H%M%S)"
JSON_OUT=""   # 若空，稍後自動設成含時間戳記檔名
CSV_OUT=""    # 若空，稍後自動設成含時間戳記檔名
SMART_DIR="./smart_logs_${NOW}"  # SMART 資料存放目錄
WRITE_JSON=0
WRITE_CSV=1

# ===== 必要工具檢查 =====
need() { command -v "$1" >/dev/null 2>&1 || { echo "ERROR: missing $1"; exit 1; }; }
need fio
need nvme
need jq
need lsblk
need awk

# ===== 參數解析 =====
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --seconds)     SECONDS_PER_TEST="${2:-60}"; shift 2;;
    --json-out)    JSON_OUT="${2:-}"; shift 2;;
    --csv-out)     CSV_OUT="${2:-}"; shift 2;;
    --smart-dir)   SMART_DIR="${2:-}"; shift 2;;
    --no-json)     WRITE_JSON=0; shift;;
    --no-csv)      WRITE_CSV=0; shift;;
    -h|--help)     sed -n '1,200p' "$0"; exit 0;;
    --)            shift; break;;
    -*)            echo "Unknown option: $1" >&2; exit 1;;
    *)             ARGS+=("$1"); shift;;
  esac
done
if [[ $# -gt 0 ]]; then ARGS+=("$@"); fi
if [[ $WRITE_JSON -eq 0 && $WRITE_CSV -eq 0 ]]; then
  echo "ERROR: --no-json 與 --no-csv 不能同時關閉"; exit 1
fi

# 未指定輸出檔名 → 自動給含時間戳記檔名
[[ -z "$JSON_OUT" ]] && JSON_OUT="./fio_nvme_results_${NOW}.json"
[[ -z "$CSV_OUT"  ]] && CSV_OUT="./fio_nvme_results_${NOW}.csv"

# 建立 SMART 資料目錄
mkdir -p "$SMART_DIR"

# ===== 目標裝置蒐集 =====
is_mounted() { lsblk -nr -o MOUNTPOINT "$1" | grep -qE '.'; }
TARGETS=()
if [[ ${#ARGS[@]} -gt 0 ]]; then
  for a in "${ARGS[@]}"; do [[ -b "$a" ]] && ! is_mounted "$a" && TARGETS+=("$a"); done
else
  # 自動抓未掛載的 nvmeXn1
  while IFS= read -r dev; do
    base="/dev/${dev}"; [[ "$dev" =~ ^nvme[0-9]+n1$ ]] || continue
    [[ -b "$base" ]] && ! is_mounted "$base" && TARGETS+=("$base")
  done < <(lsblk -rno NAME,TYPE | awk '$2=="disk"{print $1}')
fi
[[ ${#TARGETS[@]} -gt 0 ]] || { echo "No eligible NVMe namespaces found."; exit 1; }

# ===== CPU pinning（可選）=====
if command -v nproc >/dev/null 2>&1; then
  CPU_MAX=$(( $(nproc) - 1 )); (( CPU_MAX < 0 )) && CPU_MAX=0
else
  CPU_MAX=16
fi
CPUS_ALLOWED="0-${CPU_MAX}"

# ===== 共用 FIO 參數 =====
COMMON=(
  --time_based=1
  --runtime="${SECONDS_PER_TEST}"
  --ioengine=libaio
  --direct=1
  --randrepeat=0
  --random_generator=tausworthe64
  --group_reporting=1
)

# ===== 解析工具 =====
sum_field() {
  local json="$1" side="$2" field="$3"
  jq -r "[.jobs[].${side}.${field}] | add // 0" <<<"$json"
}
to_gbps() {
  awk -v v="$1" 'BEGIN{printf "%.3f", v/1e9}'
}

# ===== SMART 資料收集函數 =====
collect_smart_data() {
  local dev="$1" sn="$2" timestamp="$3"
  local safe_sn="${sn//[^a-zA-Z0-9_-]/_}"  # 清理檔名特殊字元
  local smart_file="${SMART_DIR}/${safe_sn}_${timestamp}.txt"
  local smart_json="${SMART_DIR}/${safe_sn}_${timestamp}.json"
  
  echo "=== SMART Data for $dev (SN: $sn) ===" > "$smart_file"
  echo "Timestamp: $timestamp" >> "$smart_file"
  echo "Device: $dev" >> "$smart_file"
  echo "" >> "$smart_file"
  
  # 收集 SMART Log
  echo "--- SMART Health Information Log ---" >> "$smart_file"
  nvme smart-log "$dev" >> "$smart_file" 2>&1 || echo "Failed to get smart-log" >> "$smart_file"
  echo "" >> "$smart_file"
  
  # 收集 JSON 格式的 SMART 資料
  nvme smart-log -o json "$dev" > "$smart_json" 2>&1 || echo '{}' > "$smart_json"
  
  # 收集額外的裝置資訊
  echo "--- Device Self-test Log ---" >> "$smart_file"
  nvme device-self-test "$dev" >> "$smart_file" 2>&1 || echo "Self-test not available" >> "$smart_file"
  echo "" >> "$smart_file"
  
  echo "--- Error Log ---" >> "$smart_file"
  nvme error-log "$dev" >> "$smart_file" 2>&1 || echo "No errors logged" >> "$smart_file"
  echo "" >> "$smart_file"
  
  # 解析關鍵 SMART 參數
  local temp health_status pec avail_spare used_percent data_units_read data_units_written
  
  if [[ -f "$smart_json" ]] && [[ -s "$smart_json" ]]; then
    temp=$(jq -r '.temperature // "N/A"' "$smart_json")
    health_status=$(jq -r '.critical_warning // "0"' "$smart_json")
    pec=$(jq -r '.percentage_used // "N/A"' "$smart_json")
    avail_spare=$(jq -r '.avail_spare // "N/A"' "$smart_json")
    used_percent=$(jq -r '.percent_used // "N/A"' "$smart_json")
    data_units_read=$(jq -r '.data_units_read // "N/A"' "$smart_json")
    data_units_written=$(jq -r '.data_units_written // "N/A"' "$smart_json")
  else
    temp="N/A"; health_status="N/A"; pec="N/A"; avail_spare="N/A"
    used_percent="N/A"; data_units_read="N/A"; data_units_written="N/A"
  fi
  
  # 回傳關鍵參數（用於 JSON/CSV）
  echo "${temp}|${health_status}|${pec}|${avail_spare}|${used_percent}|${data_units_read}|${data_units_written}|${smart_file}"
}

WORKDIR="$(mktemp -d /tmp/fio_nvme_4corner.XXXXXX)"
cleanup(){ rm -rf "$WORKDIR"; }
trap cleanup EXIT

RESULTS="[]"

# ===== 準備 CSV =====
csv_escape() {
  local s="${1//\"/\"\"}"
  printf '"%s"' "$s"
}
if [[ $WRITE_CSV -eq 1 ]]; then
  printf 'device,serial,firmware,model,seq_write_gbps,seq_read_gbps,rand_write_iops,rand_read_iops,temperature_c,critical_warning,percent_used,avail_spare,data_units_read,data_units_written,smart_log_file\n' > "$CSV_OUT"
fi

echo "[INFO] Targets: ${TARGETS[*]}"
echo "[INFO] Per-test runtime: ${SECONDS_PER_TEST}s"
echo "[INFO] CPU allow list: ${CPUS_ALLOWED}"
echo "[INFO] SMART logs dir: $SMART_DIR"
echo "[INFO] JSON out: $([[ $WRITE_JSON -eq 1 ]] && echo "$JSON_OUT" || echo "disabled")"
echo "[INFO] CSV  out: $([[ $WRITE_CSV -eq 1 ]] && echo "$CSV_OUT"  || echo "disabled")"
echo

for dev in "${TARGETS[@]}"; do
  TEST_TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
  
  ID_JSON="$(nvme id-ctrl -o json "$dev" 2>/dev/null || true)"
  if [[ -z "$ID_JSON" ]]; then
    echo "[WARN] nvme id-ctrl failed for $dev, skipping"
    continue
  fi
  SN="$(jq -r '.sn // empty' <<<"$ID_JSON" | sed 's/[[:space:]]\+$//')"
  FW="$(jq -r '.fr // empty' <<<"$ID_JSON" | sed 's/[[:space:]]\+$//')"
  MN="$(jq -r '.mn // empty' <<<"$ID_JSON" | sed 's/[[:space:]]\+$//')"

  echo "[RUN ] $dev  SN=$SN  FW=$FW"

  # SEQ WRITE
  W_JSON="$WORKDIR/seqw.json"
  fio --name=seqw --filename="$dev" "${COMMON[@]}" --bs=128k  --numjobs=1 --iodepth=32  --rw=write    --output="$W_JSON" --output-format=json >/dev/null
  W_BPS="$(sum_field "$(cat "$W_JSON")" write bw_bytes)"
  SEQW_GBPS="$(to_gbps "$W_BPS")"

  # SEQ READ
  R_JSON="$WORKDIR/seqr.json"
  fio --name=seqr --filename="$dev" "${COMMON[@]}" --bs=128k --numjobs=1 --iodepth=32  --rw=read     --output="$R_JSON" --output-format=json >/dev/null
  R_BPS="$(sum_field "$(cat "$R_JSON")" read bw_bytes)"
  SEQR_GBPS="$(to_gbps "$R_BPS")"

  # RAND WRITE
  RW_JSON="$WORKDIR/randw.json"
  fio --name=randw --filename="$dev" "${COMMON[@]}" --bs=4k   --numjobs=16 --iodepth=32 --rw=randwrite --output="$RW_JSON" --output-format=json >/dev/null
  RANDW_IOPS="$(sum_field "$(cat "$RW_JSON")" write iops)"

  # RAND READ
  RR_JSON="$WORKDIR/randr.json"
  fio --name=randr --filename="$dev" "${COMMON[@]}" --bs=4k  --numjobs=16 --iodepth=32 --rw=randread  --output="$RR_JSON" --output-format=json >/dev/null
  RANDR_IOPS="$(sum_field "$(cat "$RR_JSON")" read iops)"

  # ===== 收集測試後 SMART 資料 =====
  echo "[SMART] Collecting post-test SMART data for $dev (SN: $SN)..."
  SMART_POST=$(collect_smart_data "$dev" "$SN" "${TEST_TIMESTAMP}")
  IFS='|' read -r temp_post health_post pec_post spare_post used_post read_post written_post smart_file_post <<< "$SMART_POST"

  # 累積 JSON
  ENTRY="$(jq -n \
    --arg device "$dev" \
    --arg sn "$SN" \
    --arg fw "$FW" \
    --arg model "$MN" \
    --arg seqw_gbps "$SEQW_GBPS" \
    --arg seqr_gbps "$SEQR_GBPS" \
    --arg randw_iops "$RANDW_IOPS" \
    --arg randr_iops "$RANDR_IOPS" \
    --arg temp "$temp_post" \
    --arg health "$health_post" \
    --arg pec "$pec_post" \
    --arg spare "$spare_post" \
    --arg used "$used_post" \
    --arg read "$read_post" \
    --arg written "$written_post" \
    --arg smart_file "$smart_file_post" \
    '{
      device: $device,
      serial: $sn,
      firmware: $fw,
      model: $model,
      seq_write_gbps: ($seqw_gbps|tonumber),
      seq_read_gbps:  ($seqr_gbps|tonumber),
      rand_write_iops: ($randw_iops|tonumber),
      rand_read_iops:  ($randr_iops|tonumber),
      smart: {
        temperature_c: $temp,
        critical_warning: $health,
        percent_used: $pec,
        avail_spare: $spare,
        percentage_used: $used,
        data_units_read: $read,
        data_units_written: $written,
        log_file: $smart_file
      }
    }'
  )"
  RESULTS="$(jq -c --argjson obj "$ENTRY" '. + [$obj]' <<<"$RESULTS")"

  # 寫入 CSV
  if [[ $WRITE_CSV -eq 1 ]]; then
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
      "$(csv_escape "$dev")" \
      "$(csv_escape "$SN")" \
      "$(csv_escape "$FW")" \
      "$(csv_escape "$MN")" \
      "$SEQW_GBPS" \
      "$SEQR_GBPS" \
      "$RANDW_IOPS" \
      "$RANDR_IOPS" \
      "$temp_post" \
      "$health_post" \
      "$used_post" \
      "$spare_post" \
      "$read_post" \
      "$written_post" \
      "$(csv_escape "$smart_file_post")" \
      >> "$CSV_OUT"
  fi

  echo "[OK  ] $dev -> SEQW=${SEQW_GBPS} GB/s  SEQR=${SEQR_GBPS} GB/s  RANDW=${RANDW_IOPS} IOPS  RANDR=${RANDR_IOPS} IOPS"
  echo "[SMART] Temperature: ${temp_post}°C, Health: ${health_post}, Used: ${used_post}%"
done

# 輸出 JSON
if [[ $WRITE_JSON -eq 1 ]]; then
  jq -n --arg tested_at "$(date --iso-8601=seconds)" \
        --arg host "$(hostname -s)" \
        --arg seconds "${SECONDS_PER_TEST}" \
        --arg cpu_allow "${CPUS_ALLOWED}" \
        --arg smart_dir "$SMART_DIR" \
        --argjson results "$RESULTS" \
  '{
    tested_at: $tested_at,
    host: $host,
    per_test_seconds: ($seconds|tonumber),
    cpu_allow: $cpu_allow,
    smart_logs_directory: $smart_dir,
    results: $results
  }' | tee "$JSON_OUT" >/dev/null
fi

echo
[[ $WRITE_JSON -eq 1 ]] && echo "[DONE] Summary JSON -> $JSON_OUT"
[[ $WRITE_CSV -eq 1  ]] && echo "[DONE] Summary CSV  -> $CSV_OUT"
echo "[DONE] SMART logs   -> $SMART_DIR"
echo
echo "[INFO] SMART logs are organized by Serial Number:"
ls -lh "$SMART_DIR" | tail -n +2
