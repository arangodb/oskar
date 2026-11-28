#!/usr/bin/env fish
# Job arangodb-RELEASE-404---sign-packages (400-PREPARE, 4.0+ only): detached
# GPG signatures (.asc) for the TAR.GZ packages and the object files archives of
# the release in stage1 (403 then copies them to stage2 with the packages), made
# by the source's own scripts/packaging/sign-packages.sh exactly
# like the nightly - same key (package-signing .gnupg4, KEYNAME 86FEC04D, as
# for the 3.x repositories in 405), checked out by the job into signing-keys/.
# Every signature is verified afterwards. Needs ARANGO_SIGN_PASSWD.
source jenkins/helper/jenkins.fish

if test -z "$RELEASE_TAG"
  echo "RELEASE_TAG required"
  exit 1
end
if test -z "$ARANGO_SIGN_PASSWD"
  echo "ARANGO_SIGN_PASSWD required"
  exit 1
end

set -l KEYS $WORKSPACE/signing-keys/.gnupg4
if not test -d $KEYS
  echo "FATAL: $KEYS does not exist (the job checks out arangodb-helper/package-signing into signing-keys)"
  exit 1
end

cleanPrepareLockUpdateClear
and cleanWorkspace
and switchBranches "$RELEASE_TAG" "$RELEASE_TAG" true
and findArangoDBVersion
or begin ; unlockDirectory ; exit 1 ; end

umask 000
set -l LINUX /mnt/buildfiles/stage1/$RELEASE_TAG/release/packages/Enterprise/Linux
set -l files (pushd $LINUX ; and find . -maxdepth 1 -type f -name "arangodb4e-*$ARANGODB_VERSION""_*.tar.gz" -printf '%f\n' | sort ; and popd)
set -l s 0

if test (count $files) -eq 0
  echo "FATAL: no packages of $ARANGODB_VERSION in $LINUX"
  set s 1
else
  echo "signing with key $KEYNAME:"
  printf '  %s\n' $files
  # the keyring is copied into the container (gpg needs a private, writable
  # home) and is gone with it; the passphrase is passed as environment only
  "$DOCKER" run --rm -u (id -u):(id -g) -e HOME=/tmp \
      -e ARANGO_SIGN_PASSWD -e KEYNAME=$KEYNAME \
      -v $KEYS:/keys:ro -v $LINUX:/pkgs \
      -v $WORKDIR/work/ArangoDB/scripts/packaging:/packaging:ro \
      --entrypoint bash $DOCKER_URL_PREFIX(findStaticBuildImage) -c '
        set -e
        mkdir -m 700 /tmp/gnupg
        cp -r /keys/. /tmp/gnupg/
        chmod -R go-rwx /tmp/gnupg
        trap "gpgconf --homedir /tmp/gnupg --kill gpg-agent >/dev/null 2>&1 || true" EXIT
        cd /pkgs
        GNUPGHOME=/tmp/gnupg bash /packaging/sign-packages.sh "$@"
        for f in "$@"; do
          gpg2 --homedir /tmp/gnupg --no-permission-warning --verify "$f.asc" "$f"
        done
        echo "all signatures verified"' sign $files
  set s $status
end

# keep the signatures as build artifacts of this job as well (archived by the
# job from $WORKSPACE/artifacts, also when signing failed half way)
rm -rf $WORKSPACE/artifacts
and mkdir -p $WORKSPACE/artifacts/Linux
and for f in $files
      test -f $LINUX/$f.asc; and cp -a $LINUX/$f.asc $WORKSPACE/artifacts/Linux/
    end

cd "$HOME/$NODE_NAME/$OSKAR" ; unlockDirectory
exit $s
