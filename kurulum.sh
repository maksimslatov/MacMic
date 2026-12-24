#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

REBUILD_APK=0
ASSUME_YES=0

for arg in "$@"; do
  case "$arg" in
    --rebuild-apk) REBUILD_APK=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    --help|-h)
      cat <<'EOF'
Kullanım: ./kurulum.sh [--rebuild-apk] [--yes]

  --rebuild-apk  Repodaki hazır MacMic.apk yerine APK'yı Android kaynağından yeniden derle.
  --yes, -y      Gerekli kurulum adımlarında onay sorma (Homebrew ile BlackHole kurulumu vb.).
  --help, -h     Bu yardımı göster.
EOF
      exit 0
      ;;
    *) echo "Bilinmeyen seçenek: $arg (yardım için --help)" >&2; exit 2 ;;
  esac
done

step() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m  ✓ %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m  ! %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mHata: %s\033[0m\n' "$*" >&2; exit 1; }

confirm() {
  local prompt="$1"
  if [[ "$ASSUME_YES" -eq 1 ]]; then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    return 1
  fi
  local answer=""
  read -r -p "$prompt" answer || true
  [[ -z "$answer" || "$answer" =~ ^[EeYy] ]]
}

[[ "$(uname -s)" == "Darwin" ]] || die "MacMic kurulumu yalnızca macOS üzerinde çalışır."

# ---------------------------------------------------------------------------
step "[1/6] Gerekli araçlar kontrol ediliyor"
# ---------------------------------------------------------------------------
if ! xcode-select -p >/dev/null 2>&1; then
  warn "Xcode Command Line Tools kurulu değil. Kurulum penceresi açılıyor..."
  xcode-select --install 2>/dev/null || true
  die "Xcode Command Line Tools kurulumu tamamlanınca ./kurulum.sh komutunu tekrar çalıştırın."
fi
ok "Xcode Command Line Tools hazır"

missing=()
for cmd in git curl python3 clang swiftc; do
  command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done
if [[ ${#missing[@]} -gt 0 ]]; then
  if command -v brew >/dev/null 2>&1; then
    warn "Eksik araçlar Homebrew ile kuruluyor: ${missing[*]}"
    for pkg in "${missing[@]}"; do brew install "$pkg" || die "Kurulamadı: $pkg"; done
  else
    die "Eksik araçlar: ${missing[*]}. Xcode Command Line Tools ve Python 3 kurun."
  fi
fi
if ! command -v openssl >/dev/null 2>&1; then
  command -v brew >/dev/null 2>&1 && brew install openssl || die "openssl bulunamadı."
fi
ok "git, curl, python3, clang, swiftc, openssl hazır"

# ---------------------------------------------------------------------------
step "[2/6] BlackHole 2ch kontrol ediliyor"
# ---------------------------------------------------------------------------
has_blackhole() {
  [[ -d "/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver" ]] && return 0
  system_profiler SPAudioDataType 2>/dev/null | grep -q "BlackHole 2ch"
}
BLACKHOLE_READY=1
if has_blackhole; then
  ok "BlackHole 2ch bulundu"
else
  BLACKHOLE_READY=0
  warn "BlackHole 2ch bulunamadı (Discord'a mikrofon aktarımı için gerekli)."
  if command -v brew >/dev/null 2>&1; then
    if confirm "BlackHole 2ch Homebrew ile kurulsun mu? [E/h] "; then
      step "BlackHole 2ch kuruluyor"
      if brew install --cask blackhole-2ch; then
        BLACKHOLE_READY=1
        ok "BlackHole 2ch kuruldu"
      else
        warn "BlackHole 2ch kurulamadı. Elle kurulum: https://existential.audio/blackhole/"
      fi
    else
      warn "BlackHole 2ch atlandı. Elle kurulum: https://existential.audio/blackhole/"
    fi
  else
    warn "Homebrew bulunamadı. BlackHole 2ch'yi elle kurun: https://existential.audio/blackhole/"
  fi
fi

# ---------------------------------------------------------------------------
step "[3/6] Eşleşme anahtarı ve Android APK'sı hazırlanıyor"
# ---------------------------------------------------------------------------
if [[ ! -s macmic.key ]]; then
  if command -v openssl >/dev/null 2>&1; then
    (umask 077; openssl rand -base64 32 > macmic.key)
    ok "Yeni macmic.key üretildi"
  else
    die "macmic.key yok ve openssl bulunamadı."
  fi
else
  ok "macmic.key hazır"
fi

if [[ "$REBUILD_APK" -eq 1 || ! -f MacMic.apk ]]; then
  step "Android APK'sı derleniyor (JDK 17 + Android SDK 35 gerekir)"
  [[ -x ./build-android.sh ]] || chmod +x ./build-android.sh
  ./build-android.sh
  ok "MacMic.apk derlendi"
else
  ok "Hazır APK kullanılıyor: $ROOT/MacMic.apk"
fi

# Telefon USB ile bağlıysa ve adb varsa isteğe bağlı kurulum.
ADB=""
ADB="$(command -v adb 2>/dev/null || true)"
if [[ -z "$ADB" ]]; then
  for candidate in "$HOME/Library/Android/sdk/platform-tools/adb" \
                   "/opt/homebrew/share/android-commandlinetools/platform-tools/adb"; do
    if [[ -x "$candidate" ]]; then ADB="$candidate"; break; fi
  done
fi
if [[ -n "$ADB" ]]; then
  devices="$("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1}')"
  if [[ -n "$devices" ]]; then
    if confirm "Bağlı Android cihaz(lar)ına MacMic.apk kurulsun mu? [E/h] "; then
      # shellcheck disable=SC2086
      for serial in $devices; do
        if "$ADB" -s "$serial" install -r "$ROOT/MacMic.apk"; then
          ok "APK yüklendi: $serial"
        else
          warn "APK yüklenemedi: $serial"
        fi
      done
    fi
  fi
fi

# ---------------------------------------------------------------------------
step "[4/6] Mac alıcısı derleniyor"
# ---------------------------------------------------------------------------
echo "  İlk derlemede WebRTC Audio Processing, Abseil ve RNNoise indirilip derlenir."
echo "  Bu adım internet bağlantısı gerektirir ve birkaç dakika sürebilir..."
[[ -x ./build-mac.sh ]] || chmod +x ./build-mac.sh
./build-mac.sh
[[ -x "$ROOT/bin/macmic" ]] || die "Derleme tamamlandı ancak bin/macmic bulunamadı."
ok "Alıcı hazır: $ROOT/bin/macmic"

# ---------------------------------------------------------------------------
step "[5/6] BlackHole 48 kHz olarak ayarlanıyor"
# ---------------------------------------------------------------------------
if [[ "$BLACKHOLE_READY" -eq 1 ]]; then
  tmp_swift="$(mktemp "${TMPDIR:-/tmp}/macmic-rate.XXXXXX.swift")"
  cat > "$tmp_swift" <<'SWIFT'
import CoreAudio
import Foundation

let targetName = "BlackHole 2ch"

func deviceName(_ id: AudioObjectID) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var name: CFString = "" as CFString
    var size = UInt32(MemoryLayout<CFString>.size)
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr else { return nil }
    return name as String
}

var listAddress = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDevices,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)
var listSize: UInt32 = 0
guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &listSize) == noErr,
      listSize > 0 else {
    fputs("Ses aygıtları listelenemedi.\n", stderr)
    exit(1)
}
var ids = [AudioDeviceID](repeating: 0, count: Int(listSize) / MemoryLayout<AudioDeviceID>.size)
guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &listSize, &ids) == noErr else {
    fputs("Ses aygıtları okunamadı.\n", stderr)
    exit(1)
}
guard let device = ids.first(where: { deviceName($0) == targetName }) else {
    fputs("BlackHole 2ch aygıtı bulunamadı.\n", stderr)
    exit(2)
}

var rateAddress = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyNominalSampleRate,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)
var rate: Float64 = 0
var rateSize = UInt32(MemoryLayout<Float64>.size)
guard AudioObjectGetPropertyData(device, &rateAddress, 0, nil, &rateSize, &rate) == noErr else {
    fputs("BlackHole örnekleme hızı okunamadı.\n", stderr)
    exit(1)
}
if abs(rate - 48000) < 0.5 {
    print("BlackHole 2ch zaten 48.000 Hz.")
    exit(0)
}
var targetRate: Float64 = 48000
if AudioObjectSetPropertyData(device, &rateAddress, 0, nil, UInt32(MemoryLayout<Float64>.size), &targetRate) != noErr {
    fputs("BlackHole 2ch 48.000 Hz olarak ayarlanamadı; Ses MIDI Ayarları'ndan elle ayarlayın.\n", stderr)
    exit(1)
}
rate = 0
_ = AudioObjectGetPropertyData(device, &rateAddress, 0, nil, &rateSize, &rate)
print("BlackHole 2ch 48.000 Hz olarak ayarlandı.")
SWIFT
  if swift "$tmp_swift"; then
    ok "BlackHole 2ch örnekleme hızı 48 kHz"
  else
    warn "BlackHole 2ch hızı otomatik ayarlanamadı. Ses MIDI Ayarları'ndan 48.000 Hz yapın."
  fi
  rm -f "$tmp_swift"
else
  warn "BlackHole 2ch olmadığı için örnekleme hızı ayarlanamadı."
fi

# ---------------------------------------------------------------------------
step "[6/6] macmic komutu Terminal'e kuruluyor"
# ---------------------------------------------------------------------------
INSTALL_DIR=""
if [[ -w /usr/local/bin ]]; then
  INSTALL_DIR="/usr/local/bin"
elif [[ -w /opt/homebrew/bin ]]; then
  INSTALL_DIR="/opt/homebrew/bin"
else
  INSTALL_DIR="$HOME/.local/bin"
  mkdir -p "$INSTALL_DIR"
fi

TARGET="$ROOT/bin/macmic"
if [[ -e "$INSTALL_DIR/macmic" && ! -L "$INSTALL_DIR/macmic" ]]; then
  mv "$INSTALL_DIR/macmic" "$INSTALL_DIR/macmic.bak"
  warn "Eski $INSTALL_DIR/macmic yedeklendi: macmic.bak"
fi
ln -sfn "$TARGET" "$INSTALL_DIR/macmic"
ok "Komut bağlandı: $INSTALL_DIR/macmic -> $TARGET"

# Zsh alias'ları PATH'in önüne geçebilir; tanımlı blokla alias'ı güncel tut.
if [[ "${SHELL:-}" == */zsh || -f "$HOME/.zshrc" ]]; then
  touch "$HOME/.zshrc"
  tmp_rc="$(mktemp "${TMPDIR:-/tmp}/macmic-zshrc.XXXXXX")"
  awk '
    /^# >>> MacMic >>>$/ { skip=1; next }
    /^# <<< MacMic <<<$/ { skip=0; next }
    !skip { print }
  ' "$HOME/.zshrc" > "$tmp_rc"
  {
    printf '\n# >>> MacMic >>>\n'
    printf 'export PATH="$HOME/.local/bin:$PATH"\n'
    printf 'alias macmic=%q\n' "$TARGET"
    printf '# <<< MacMic <<<\n'
  } >> "$tmp_rc"
  mv "$tmp_rc" "$HOME/.zshrc"
  ok "~/.zshrc güncellendi (macmic alias ve PATH)"
fi

# ---------------------------------------------------------------------------
printf '\n\033[1;32mMacMic kurulumu tamamlandı!\033[0m\n\n'
cat <<EOF
Telefon:
  • Uygulama: $ROOT/MacMic.apk
  • APK'yı telefona aktarıp kurun (bilinmeyen kaynaklara izin verin) veya USB hata ayıklama açıkken:
      adb install -r "$ROOT/MacMic.apk"

Mac:
  • Yeni bir Terminal açın (veya: source ~/.zshrc), ardından çalıştırın:
      macmic
  • İsterseniz aynı Terminal'de doğrudan: $TARGET
  • Discord girişi: BlackHole 2ch   |   Çıkış: hoparlör veya kulaklık
  • Mac'in varsayılan çıkışı da aynı hoparlör/kulaklık olmalı.
  • İlk çalıştırmada macOS sistem sesi kaydı izni isteyebilir; Terminal'e izin verin.
    İzin verdikten sonra Terminal'i yeniden açmanız gerekebilir.

Telefonda:
  • MacMic'i açın, Başlat'a dokunun ve mikrofon iznini verin.
  • Mac'te ses çalarken Terminal'de "Mac çıkış sesi doğrulandı" mesajını bekleyin.

Tanılama:
  macmic --stats    seviyeler, filtre durumu, paket kaybı ve tampon
  macmic --check    telefonsuz 5 saniyelik ses yolu testi
  macmic --strict   hoparlör sesi varken mikrofonu sustur
  macmic --help     tüm seçenekler

Not: Bu depodaki MacMic.apk ve macmic.key herkese açık varsayılan anahtarı kullanır.
Kendi özel anahtarınız için macmic.key dosyasını silip ./build-android.sh çalıştırın.
EOF
if [[ "$BLACKHOLE_READY" -ne 1 ]]; then
  printf '\n\033[1;33mUyarı: BlackHole 2ch kurulu değil; kurmadan ses aktarımı yapılamaz.\033[0m\n'
fi
