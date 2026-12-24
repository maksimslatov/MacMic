#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ ! -s macmic.key ]]; then
  echo "Üretiliyor: macmic.key (eşleşme anahtarı)"
  (umask 077; openssl rand -base64 32 >macmic.key)
fi

if [[ -z "${JAVA_HOME:-}" ]]; then
  if [[ -x /usr/libexec/java_home ]]; then
    JAVA_HOME=$(/usr/libexec/java_home -v 17)
  else
    JAVA_HOME=${JAVA_HOME:?JAVA_HOME ayarlayın (JDK 17 gerekli)}
  fi
  export JAVA_HOME
fi

sdk=""
if [[ -f android/local.properties ]]; then
  sdk=$(sed -n 's/^sdk\.dir=//p' android/local.properties)
fi
if [[ -z "$sdk" ]]; then
  for candidate in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" \
                   "/opt/homebrew/share/android-commandlinetools" "/usr/local/share/android-commandlinetools"; do
    if [[ -n "$candidate" && -d "$candidate/build-tools" ]]; then sdk="$candidate"; break; fi
  done
fi
if [[ -z "$sdk" || ! -d "$sdk" ]]; then
  echo "Android SDK bulunamadı. ANDROID_HOME ayarlayın veya android/local.properties içine sdk.dir yazın." >&2
  exit 1
fi
export ANDROID_HOME="$sdk"
export ANDROID_SDK_ROOT="$sdk"
if [[ ! -f android/local.properties ]]; then
  printf 'sdk.dir=%s\n' "$sdk" > android/local.properties
fi

(cd android && ./gradlew :app:assembleRelease)

sourceAPK=android/app/build/outputs/apk/release/app-release.apk

apksigner=$(find "$sdk/build-tools" -maxdepth 2 -name apksigner -type f 2>/dev/null | sort -V | tail -1 || true)
if [[ -n "$apksigner" ]]; then
  "$apksigner" verify --verbose "$sourceAPK"
else
  echo "Uyarı: apksigner bulunamadı, imza doğrulaması atlandı." >&2
fi

install -m 600 "$sourceAPK" MacMic.apk
if [[ -n "${MACMIC_COPY_TO:-}" ]]; then
  mkdir -p "$MACMIC_COPY_TO"
  install -m 600 MacMic.apk "$MACMIC_COPY_TO/MacMic.apk"
fi
echo "APK hazır: MacMic.apk"
