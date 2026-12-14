#!/usr/bin/env fish

if test -z "$RELEASE_TAG"
  echo "RELEASE_TAG required"
  exit 1
end

set -xg SRC .
set -xg DST /mnt/buildfiles/stage1/$RELEASE_TAG

umask 000
not test -d $DST/release/snippets; and mkdir -p $DST/release/snippets
not test -d $DST/release/source; and mkdir -p $DST/release/source
not test -d $DST/release/packages/Enterprise/Linux; and mkdir -p $DST/release/packages/Enterprise/Linux

set -g s 0
set -g pkgs 0

# TAR.GZ server, client and debug symbols, and the object files archive
# (arangodb4e-linux-object_files_*), all Enterprise
for pattern in "arangodb4e-linux-*.tar.gz" "arangodb4e-client-linux-*.tar.gz" "arangodb4e-dbg-linux-*.tar.gz"
  set files (pushd $SRC ; and find . -maxdepth 1 -type f -name "$pattern" ; and popd)
  for file in $files
    cp -a $SRC/$file $DST/release/packages/Enterprise/Linux ; or set -g s 1
    set -g pkgs 1
  end
end

for pattern in "ArangoDB-*.tar.gz" "ArangoDB-*.tar.gz.asc" "ArangoDB-*.tar.bz2" "ArangoDB-*.tar.bz2.asc" "ArangoDB-*.zip" "ArangoDB-*.zip.asc"
  set files (pushd $SRC ; and find . -maxdepth 1 -type f -name "$pattern" ; and popd)
  for file in $files
    cp -a $SRC/$file $DST/release/source ; or set -g s 1
  end
end

for pattern in "*.html"
  set files (pushd $SRC ; and find . -maxdepth 1 -type f -name "$pattern" ; and popd)
  for file in $files
    cp -a $SRC/$file $DST/release/snippets ; or set -g s 1
  end
end

# Source revisions of the build, only with packages (the source job has an
# incomplete one)
if test $pkgs -eq 1
  for file in sourceInfo.log sourceInfo.json
    if test -f $SRC/$file
      cp -a $SRC/$file $DST/release
    else
      echo "WARNING: $file not in the workspace, not copied"
    end
  end
end

set -l s $status
exit $s
