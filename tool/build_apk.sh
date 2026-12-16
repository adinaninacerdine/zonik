#!/usr/bin/env bash
# Construit l'APK release et le nomme d'après la version de pubspec.yaml :
#   build/zonik-1.3.0.apk          (32 bits : tous les téléphones ARM, dont les anciens)
#   build/zonik-1.3.0-arm64.apk    (seulement si la cible android-arm64 est demandée)
# Usage : tool/build_apk.sh [cible]   (défaut : android-arm, comme le Redmi 9C ;
#         android-arm,android-arm64 pour sortir aussi un APK 64 bits)
#
# --split-debug-info : les informations de débogage du code Dart sortent de
# l'APK (elles vont dans build/symbols/<version>, à garder pour lire une trace
# d'erreur de cette version). L'app tourne exactement pareil, en plus léger.
#
# --split-per-abi : un APK par architecture. Sans lui, les bibliothèques natives
# des plugins (ML Kit, TensorFlow Lite, SQLite) sont embarquées pour toutes les
# architectures, alors qu'un téléphone n'en utilise qu'une : l'APK pèse le double.
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET="${1:-android-arm}"
VERSION="$(grep -m1 '^version:' pubspec.yaml | awk '{print $2}' | cut -d+ -f1)"
BUILD="$(grep -m1 '^version:' pubspec.yaml | awk '{print $2}' | cut -s -d+ -f2)"
OUTDIR="build/app/outputs/flutter-apk"

echo "Zonik ${VERSION} (build ${BUILD:-?}) — cible ${TARGET}"
rm -f "${OUTDIR}"/app-*-release.apk
flutter build apk --release --split-per-abi --target-platform "${TARGET}" \
  --split-debug-info="build/symbols/${VERSION}"

made=0
for abi in armeabi-v7a arm64-v8a x86_64; do
  src="${OUTDIR}/app-${abi}-release.apk"
  [ -f "${src}" ] || continue
  case "${abi}" in
    armeabi-v7a) out="build/zonik-${VERSION}.apk" ;;
    arm64-v8a)   out="build/zonik-${VERSION}-arm64.apk" ;;
    *)           out="build/zonik-${VERSION}-${abi}.apk" ;;
  esac
  cp "${src}" "${out}"
  made=1
  echo
  echo "APK prêt : ${out} ($(du -h "${out}" | cut -f1))"
  # Ce qui pèse dans l'APK : les dix plus gros fichiers, taille une fois décompressés.
  if command -v unzip >/dev/null; then
    unzip -l "${out}" | awk '$1 ~ /^[0-9]+$/ && NF >= 4 { printf "%8.1f Mo  %s\n", $1 / 1048576, $4 }' \
      | sort -rn | head -10
  fi
done
[ "${made}" = 1 ] || { echo "Aucun APK produit dans ${OUTDIR}." >&2; exit 1; }

echo
echo "Installer sur le téléphone branché : adb install -r build/zonik-${VERSION}.apk"
