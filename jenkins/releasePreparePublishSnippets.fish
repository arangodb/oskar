#!/usr/bin/env fish
source jenkins/helper/jenkins.fish

if test (count $argv) -lt 1
  echo usage: (status current-filename) "<destination>"
  exit 1
end

if test -z "$RELEASE_TAG"
  echo "RELEASE_TAG required"
  exit 1
end

umask 000

function copySnippet
  set DST $argv[1]
  set IN $argv[2]
  set PATTERN $argv[3]
  and for p in (string split " " (eval "echo $WS_SNIPPETS/$IN"))
        set f (basename $p)
        echo $f
        echo $p
        if test -z "$PATTERN"
          cp -av $p $DST/$f
        else
          cp -av $p $DST/(echo "$f" | sed $PATTERN)
        end
      end
end

function createMeta
  set -l dir $argv[1]
  set -l filter $argv[2]
  begin
    echo "{"
    for file in $dir/(ls -1 $dir | string match -- $filter | sort)
      set key (echo $file | sed -e 's:.*/meta-\(.*\).json:\1:')
      echo \"$key\":
      cat $file
      echo ","
    end
    echo \"serial\": \"(date +%s)\" "}"
  end | jq . > $dir/meta.json
end

# Enterprise: TAR.GZ, object files, docker/k8s (core, core-fips, client-tools);
# Community: the source snippet only. No DEB/RPM.
cleanPrepareLockUpdateClear
and cleanWorkspace
and switchBranches "$RELEASE_TAG" "$RELEASE_TAG" true
and findArangoDBVersion
or begin ; unlockDirectory ; exit 1 ; end

set -g SRC $argv[1]/stage1/$RELEASE_TAG
and set -g DST $argv[1]/stage2/$ARANGODB_PACKAGES
and set -g SP_SNIPPETS_CO $DST/snippets/Community
and set -g SP_SNIPPETS_EN $DST/snippets/Enterprise
and set -g WS_SNIPPETS $SRC/release/snippets
and echo "checking snippets source directory '$WS_SNIPPETS'"
and test -d $WS_SNIPPETS
and mkdir -p $SP_SNIPPETS_CO $SP_SNIPPETS_EN
and echo "========== COPYING SNIPPETS =========="
and copySnippet "$SP_SNIPPETS_CO" "download-source.html"
and cp $WS_SNIPPETS/meta-source.json $SP_SNIPPETS_CO
and copySnippet "$SP_SNIPPETS_EN" "download-arangodb"$ARANGODB_VERSION_MAJOR"e-linux*.html" 's/arangodb'$ARANGODB_VERSION_MAJOR'e-linux/linux-general/'
and copySnippet "$SP_SNIPPETS_EN" "download-docker-enterprise.html" 's/docker-enterprise/docker/'
and copySnippet "$SP_SNIPPETS_EN" "download-k8s-enterprise.html" 's/k8s-enterprise/k8s/'
and copySnippet "$SP_SNIPPETS_EN" "download-objectfiles-enterprise*.html" 's/objectfiles-enterprise/objectfiles/'
and cp $WS_SNIPPETS/meta-*-enterprise*.json $SP_SNIPPETS_EN
and echo "========== CREATE META-DATA COMMUNITY (SOURCE SNIPPET ONLY!) =========="
and createMeta $SP_SNIPPETS_CO 'meta-source.json'
and echo "========== CREATE META-DATA ENTERPRISE =========="
and createMeta $SP_SNIPPETS_EN 'meta-*json'

set -l s $status
cd "$HOME/$NODE_NAME/$OSKAR" ; unlockDirectory
exit $s
