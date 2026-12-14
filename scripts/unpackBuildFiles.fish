#!/usr/bin/fish

if test "$ARANGODB_VERSION_MAJOR" -eq 3
  if not test "$ARANGODB_VERSION_MINOR" -ge 12; and begin; test "$ARANGODB_VERSION_MINOR" -le 11; and test "$ARANGODB_VERSION_PATCH" -le 9; end
    echo "Intentionally don't unpack build files for $ARANGODB_VERSION_MAJOR.$ARANGODB_VERSION_MINOR base!"
    exit 0
  end
end

set -l BUILD_FILES_ARCHIVE "$argv[1]"

cd $INNERWORKDIR/ArangoDB

if test -z "$BUILD_FILES_ARCHIVE"
  set -l suffix ""
  if test "$ENTERPRISEEDITION" = "On"
    set suffix "e"
  end
  set -l fips ""
  if test "$FIPS" = "On"
    set fips "-fips"
  end
  set BUILD_FILES_ARCHIVE $INNERWORKDIR/arangodb$ARANGODB_VERSION_MAJOR$suffix-$PLATFORM-build_files_$BUILDMODE-$ARANGODB_VERSION"_"$ARCH$fips.tar.gz
end

echo Extract build files from: $BUILD_FILES_ARCHIVE
eval tar -zxvf "$BUILD_FILES_ARCHIVE" -C .
