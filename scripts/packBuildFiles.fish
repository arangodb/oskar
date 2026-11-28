#!/usr/bin/fish

cd $INNERWORKDIR/ArangoDB

if test "$ARANGODB_VERSION_MAJOR" -eq 3
  if not test "$ARANGODB_VERSION_MINOR" -ge 12; and begin; test "$ARANGODB_VERSION_MINOR" -le 11; and test "$ARANGODB_VERSION_PATCH" -le 9; end
    echo "Intentionally don't pack build files for $ARANGODB_VERSION_MAJOR.$ARANGODB_VERSION_MINOR.$ARANGODB_VERSION_PATCH base!"
    exit 0
  end
end

set -l suffix ""
if test "$ENTERPRISEEDITION" = "On"
  set suffix "e"
end

# the FIPS build (4.0+, FIPS axis) gets its own archive next to the regular one
set -l fips ""
if test "$FIPS" = "On"
  set fips "-fips"
end

set builddirs "build"
if test "$ARANGODB_VERSION_MAJOR" -lt 4
  set builddirs "$builddirs js/apps/system/_admin/aardvark/APP/react/build"
end
echo Working on build directories: $builddirs

rm -rf "$INNERWORKDIR/arangodb3$suffix-$PLATFORM-build_files_$BUILDMODE-$ARANGODB_VERSION"_"$ARCH$fips.tar.gz" &>/dev/null 
eval tar --checkpoint=16000 -czf "$INNERWORKDIR/arangodb3$suffix-$PLATFORM-build_files_$BUILDMODE-$ARANGODB_VERSION"_"$ARCH$fips.tar.gz" $builddirs
