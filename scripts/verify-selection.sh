#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p work/bin work/selection-cache work/selection-fixtures
for version in 4 5; do
  for suffix in encrypted encrypted_filenames solid_encrypted solid_encrypted_filenames; do
    name="test_read_format_rar${version}_${suffix}.rar"
    tar -xJOf Vendor/Sources/libarchive-3.8.9.tar.xz "libarchive-3.8.9/libarchive/test/$name.uu" | uudecode -o "work/selection-fixtures/$name"
  done
done
codecs="$PWD/Vendor/ArchiveCodecs.xcframework/macos-arm64"
rar="$PWD/Vendor/ArchiveRar.xcframework/macos-arm64"
xcrun swiftc -O -parse-as-library -swift-version 6 \
  -target arm64-apple-macosx26.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -module-cache-path work/selection-cache -I "$codecs/Headers" -L "$codecs" \
  -lArchiveCodecs -lz -lbz2 -liconv -I "$PWD/Vendor/RARSupport" -L "$rar" -lArchiveRar -lc++ \
  ArchiveDeskIOS/ArchiveModels.swift ArchiveDeskIOS/ArchiveSafety.swift ArchiveDeskIOS/OperationMetrics.swift \
  ArchiveDeskIOS/CRC32.swift ArchiveDeskIOS/ZIPArchive.swift ArchiveDeskIOS/ArchiveContainer.swift \
  ArchiveDeskIOS/MultiFormatArchive.swift ArchiveDeskIOS/RARArchive.swift \
  ArchiveDeskIOS/CoordinatedFileAccess.swift ArchiveDeskIOS/ExtractionDestination.swift \
  Tests/SelectionVerification.swift -o work/bin/selection-verification
work/bin/selection-verification
