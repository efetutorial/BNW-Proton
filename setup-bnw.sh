#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
runtime_dir="$project_dir/.runtime"
state_prefix="$runtime_dir/prefix"
state_proton="$runtime_dir/protonpath"
mkdir -p "$runtime_dir"

fail() {
  echo "Hata: $*" >&2
  exit 1
}

for program in curl python3; do
  command -v "$program" >/dev/null 2>&1 || fail "$program bulunamadı. Kurup tekrar çalıştırın."
done

UMU_RUN="${UMU_RUN:-$(command -v umu-run || true)}"
if [[ -z "$UMU_RUN" ]]; then
  for candidate in "$HOME/.local/bin/umu-run" "$HOME/.local/share/umu/umu-run" "$project_dir/.runtime/umu/umu-run"; do
    if [[ -x "$candidate" ]]; then
      UMU_RUN="$candidate"
      break
    fi
  done
fi
[[ -n "$UMU_RUN" && -x "$UMU_RUN" ]] || fail 'umu-run bulunamadı. UMU kurup tekrar çalıştırın.'

default_prefix="$project_dir/proton-clean"
if [[ -z "${WINEPREFIX:-}" && -f "$state_prefix" ]]; then
  IFS= read -r WINEPREFIX < "$state_prefix"
fi
if [[ -z "${WINEPREFIX:-}" ]]; then
  read -r -p "BNW prefix klasörü [$default_prefix]: " WINEPREFIX
  WINEPREFIX="${WINEPREFIX:-$default_prefix}"
fi
case "$WINEPREFIX" in
  '~') WINEPREFIX="$HOME" ;;
  '~/'*) WINEPREFIX="$HOME/${WINEPREFIX:2}" ;;
esac
mkdir -p "$WINEPREFIX"
WINEPREFIX="$(cd -- "$WINEPREFIX" && pwd)"

find_ge_proton() {
  local root candidate
  local found=()
  local roots=(
    "$HOME/.steam/root/compatibilitytools.d"
    "$HOME/.steam/steam/compatibilitytools.d"
    "$HOME/.local/share/Steam/compatibilitytools.d"
    "$HOME/.var/app/com.valvesoftware.Steam/data/Steam/compatibilitytools.d"
    "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam/compatibilitytools.d"
  )
  for root in "${roots[@]}"; do
    [[ -d "$root" ]] || continue
    for candidate in "$root"/GE-Proton*; do
      [[ -x "$candidate/proton" ]] && found+=("$candidate")
    done
  done
  if (( ${#found[@]} > 0 )); then
    printf '%s\n' "${found[@]}" | sort -V | tail -n 1
  fi
}

PROTONPATH="${PROTONPATH:-}"
if [[ -z "$PROTONPATH" && -f "$state_proton" ]]; then
  IFS= read -r PROTONPATH < "$state_proton"
fi
if [[ -z "$PROTONPATH" ]]; then
  PROTONPATH="$(find_ge_proton)"
fi
if [[ -z "$PROTONPATH" ]]; then
  echo 'GE-Proton bulunamadı. Önce ProtonPlus içinden Proton-GE kurun.' >&2
  read -r -p 'ProtonPlus içindeki GE-Proton klasörünün yolunu girin: ' PROTONPATH
fi
case "$PROTONPATH" in
  '~') PROTONPATH="$HOME" ;;
  '~/'*) PROTONPATH="$HOME/${PROTONPATH:2}" ;;
esac
[[ -x "$PROTONPATH/proton" ]] || fail "GE-Proton klasörü bulunamadı veya geçersiz: $PROTONPATH"
PROTONPATH="$(cd -- "$PROTONPATH" && pwd)"

temp_dir="$(mktemp -d "$runtime_dir/setup.XXXXXXXX")"
cleanup() {
  rm -rf -- "$temp_dir"
}
trap cleanup EXIT

echo 'BNW Launcher kurulumu indiriliyor...'
curl --fail --location --show-error --retry 3 --progress-bar \
  'https://baso.network/BNW%20Launcher.exe' \
  --output "$temp_dir/BNW Launcher.exe"
installer="$temp_dir/BNW Launcher.exe"

webview_exe="$WINEPREFIX/drive_c/bnw-webview/msedgewebview2.exe"
if [[ -f "$webview_exe" ]]; then
  echo 'WebView2 zaten kurulu; indirme atlandı.'
else
  webview_version='109.0.1518.78'
  webview_package="$temp_dir/webview2-runtime.nupkg"
  echo "WebView2 Fixed Version $webview_version x64 indiriliyor (200 MB üzeri)..."
  curl --fail --location --show-error --retry 3 --progress-bar \
    "https://api.nuget.org/v3-flatcontainer/webview2.runtime.x64/$webview_version/webview2.runtime.x64.$webview_version.nupkg" \
    --output "$webview_package"
  mkdir -p "$(dirname -- "$webview_exe")"
  python3 - "$webview_package" "$(dirname -- "$webview_exe")" <<'PY'
import shutil
import sys
import zipfile
from pathlib import Path, PurePosixPath

package = Path(sys.argv[1])
destination = Path(sys.argv[2])
prefix = ("contentFiles", "any", "any", "WebView2")
found_executable = False

with zipfile.ZipFile(package) as archive:
    for entry in archive.infolist():
        parts = PurePosixPath(entry.filename).parts
        if parts[:4] != prefix or len(parts) == 4:
            continue
        relative = parts[4:]
        if any(part in ("", ".", "..") for part in relative):
            raise SystemExit("Güvenli olmayan WebView2 arşiv yolu")
        output = destination.joinpath(*relative)
        if entry.is_dir():
            output.mkdir(parents=True, exist_ok=True)
            continue
        output.parent.mkdir(parents=True, exist_ok=True)
        with archive.open(entry) as source, output.open("wb") as target:
            shutil.copyfileobj(source, target)
        if relative[-1].lower() == "msedgewebview2.exe":
            found_executable = True

if not found_executable:
    raise SystemExit("WebView2 paketinde msedgewebview2.exe bulunamadı")
PY
fi

echo 'BNW Launcher seçilen Proton prefixine kuruluyor...'
WINEPREFIX="$WINEPREFIX" GAMEID=umu-bnw PROTONPATH="$PROTONPATH" \
  "$UMU_RUN" "$installer"

launcher_exe="$WINEPREFIX/drive_c/users/steamuser/AppData/Local/Baso Network/basonw.exe"
[[ -f "$launcher_exe" ]] || fail 'BNW kurulumu tamamlanmadı veya başka bir klasöre kuruldu.'

printf '%s\n' "$WINEPREFIX" > "$state_prefix.tmp"
mv -f -- "$state_prefix.tmp" "$state_prefix"
printf '%s\n' "$PROTONPATH" > "$state_proton.tmp"
mv -f -- "$state_proton.tmp" "$state_proton"
printf '%s\n' "$UMU_RUN" > "$runtime_dir/umu-run.tmp"
mv -f -- "$runtime_dir/umu-run.tmp" "$runtime_dir/umu-run"

echo 'Kurulum tamamlandı. Oyunu ./start-bnw.sh ile başlatabilirsiniz.'
