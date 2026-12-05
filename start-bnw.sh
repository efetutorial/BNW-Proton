#!/usr/bin/env bash
set -euo pipefail
bnw_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "${WINEPREFIX:-}" && -f "$bnw_dir/.runtime/prefix" ]]; then
  IFS= read -r WINEPREFIX < "$bnw_dir/.runtime/prefix"
fi
export WINEPREFIX="${WINEPREFIX:-$bnw_dir/proton-clean}"
if [[ -z "${PROTONPATH:-}" ]]; then
  if [[ -f "$bnw_dir/.runtime/protonpath" ]]; then
    IFS= read -r PROTONPATH < "$bnw_dir/.runtime/protonpath"
  else
    echo 'GE-Proton yolu bulunamadı. Önce ProtonPlus ile GE-Proton indirip ./setup-bnw.sh çalıştırın.' >&2
    exit 2
  fi
fi
export PROTONPATH
export GAMEID=umu-bnw
export PROTON_NO_ESYNC=1
export PROTON_NO_NTSYNC=1
# Keep the known Java/network fixes, but avoid routing every wait through
# wineserver. BNW_SYNC_MODE=server restores the previous synchronization mode.
case "${BNW_SYNC_MODE:-fsync}" in
  fsync) export PROTON_NO_FSYNC=0 ;;
  server) export PROTON_NO_FSYNC=1 ;;
  *) echo 'BNW_SYNC_MODE fsync veya server olmalı.' >&2; exit 2 ;;
esac
export WINEDEBUG=-all
export XCURSOR_PATH="/run/current-system/sw/share/icons:${XCURSOR_PATH:-/usr/share/icons}"
export XCURSOR_THEME="${XCURSOR_THEME:-Bibata-Modern-Ice}"
export XCURSOR_SIZE="${XCURSOR_SIZE:-24}"
PYTHON_BIN="${PYTHON_BIN:-$(command -v python3 || true)}"
UMU_RUN="${UMU_RUN:-$(command -v umu-run || true)}"
if [[ -z "$UMU_RUN" && -f "$bnw_dir/.runtime/umu-run" ]]; then
  IFS= read -r UMU_RUN < "$bnw_dir/.runtime/umu-run"
fi
if [[ -z "$UMU_RUN" && -x "$bnw_dir/.runtime/umu/umu-run" ]]; then
  UMU_RUN="$bnw_dir/.runtime/umu/umu-run"
fi
if [[ -z "$PYTHON_BIN" || ! -x "$PYTHON_BIN" ]]; then
  echo 'Python 3 bulunamadı; PYTHON_BIN ile konumunu belirtin.' >&2
  exit 2
fi
if [[ -z "$UMU_RUN" || ! -x "$UMU_RUN" ]]; then
  echo 'UMU bulunamadı; umu-run kurun veya UMU_RUN ile konumunu belirtin.' >&2
  exit 2
fi
if [[ ! -d "$PROTONPATH" ]]; then
  echo "GE-Proton bulunamadı: $PROTONPATH (PROTONPATH değişkenini ayarlayın)." >&2
  exit 2
fi
if [[ ! -f "$WINEPREFIX/drive_c/users/steamuser/AppData/Local/Baso Network/basonw.exe" ]]; then
  echo 'BNW başlatıcısı seçilen WINEPREFIX içine kurulmamış görünüyor.' >&2
  exit 2
fi
if [[ ! -f "$WINEPREFIX/drive_c/bnw-webview/msedgewebview2.exe" ]]; then
  echo 'WebView2 Fixed Version, seçilen WINEPREFIX içindeki C:\bnw-webview konumunda bulunamadı.' >&2
  exit 2
fi
if [[ ! -f "$bnw_dir/.runtime/launcher-network-compat.exe" ]]; then
  echo 'Uyumluluk yardımcısı bulunamadı: .runtime/launcher-network-compat.exe' >&2
  exit 2
fi
cd "$bnw_dir"
exec 9>"$bnw_dir/.runtime/launcher.lock"
if ! flock -n 9; then
  echo 'BNW zaten çalışıyor.'
  exit 0
fi
relay_pid=''
cleanup() {
  if [[ -n "$relay_pid" ]]; then kill "$relay_pid" 2>/dev/null || true; fi
}
trap cleanup EXIT
relay_ready() {
  "$PYTHON_BIN" -c 'import urllib.request; assert urllib.request.urlopen("http://127.0.0.1:18744/health",timeout=2).read()==b"BNW download relay ready\n"' >/dev/null 2>&1
}
if ! relay_ready; then
  "$PYTHON_BIN" "$bnw_dir/.runtime/download-relay.py" >> "$bnw_dir/.runtime/download-relay.log" 2>&1 &
  relay_pid=$!
  for attempt in {1..30}; do
    if relay_ready; then break; fi
    if ! kill -0 "$relay_pid" 2>/dev/null; then break; fi
    sleep 1
  done
  if ! relay_ready; then
    echo 'İndirme aracı başlatılamadı; .runtime/download-relay.log dosyasını kontrol edin.' >&2
    exit 1
  fi
fi
"$UMU_RUN" regedit.exe /S "$bnw_dir/proton-settings.reg"
mkdir -p "$WINEPREFIX/drive_c/bnw"
cp "$bnw_dir/.runtime/launcher-network-compat.exe" "$WINEPREFIX/drive_c/bnw/launcher-network-compat.exe"
"$UMU_RUN" 'C:\bnw\launcher-network-compat.exe' "$@" >> "$bnw_dir/launcher.log" 2>&1
