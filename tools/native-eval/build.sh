#!/bin/zsh
# Builds the macOS evaluation harness from the app's OWN source files (referenced in place, nothing copied)
# plus the thin macOS adapters in Sources/. Output: .build/native-eval
set -e
here=${0:A:h}
# APP_DIR: another checkout of ios-app/Blinder (e.g. the code before a fix, for before/after numbers).
app=${APP_DIR:-$here/../../ios-app/Blinder}
out=${OUT:-$here/.build/native-eval}
mkdir -p $here/.build
# The app's pure logic (no UIKit / AVCapture): what is measured.
appFiles=(
  App/AppLanguage.swift App/Log.swift
  Sound/SoundCatalog.swift Sound/SoundAlertPolicy.swift
  NativeVision/ColorScience.swift NativeVision/ColorNames.swift NativeVision/ColorAnalyzer.swift
  NativeVision/PixelImage.swift NativeVision/LightMeter.swift NativeVision/TrafficLightReader.swift
  NativeVision/NativeVisionText.swift
  Documents/DocumentScript.swift Documents/DocumentRecognizer.swift Documents/ProductLookup.swift
  Pointing/PointingGeometry.swift Pointing/PointingFinder.swift
  Detection/DetectionPacket.swift Detection/Vocabulary.swift Detection/OpenVocabulary.swift
  Safety/SafetyFilter.swift
)
sources=()
for f in $appFiles; do sources+=$app/$f; done
sources+=($here/Sources/*.swift)
# The app's settings: Swift 6, main-actor default isolation, approachable concurrency.
xcrun swiftc -O -swift-version 6 -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  -enable-upcoming-feature InferSendableFromCaptures -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
  -enable-upcoming-feature DisableOutwardActorInference \
  -target arm64-apple-macosx26.0 -module-name NativeEval \
  $sources -o $out
echo "built $out"
