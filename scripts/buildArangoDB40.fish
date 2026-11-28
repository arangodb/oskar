#!/usr/bin/env fish
# Static builds of ArangoDB 4.0+ in the 4.0 build image
# (public.ecr.aws/b0b8h2r4/arangodb/ubuntubuildarangodb-40: clang 22,
# OpenSSL in /opt, libomp in /opt/omp).
#
# Release-type builds (no SAN, no coverage) use the same CMake presets as the
# CircleCI nightly packages (nightly-package-{x64,arm64}[-fips] from the
# source's CMakePresets.json), so a Jenkins release is built exactly like the
# nightly. After "install" they also:
#   - fetch the starter and rclone pinned (with sha256) in VERSIONS into the
#     install tree (scripts/packaging/fetch-aux-binaries.sh),
#   - pack the object files archive (scripts/packaging/pack-object-files.sh,
#     enterprise, non-maintainer builds only) and verify that it relinks.
# With FIPS=On (the FIPS axis of the Jenkins build matrix) the -fips preset is
# built instead, like the nightly's separate FIPS compile: it only feeds the
# arangodb/core-fips image, so no object files (they belong to the static
# packages). The install tree is build/install either way, as for 3.12.
source ./scripts/lib/build.fish

if test "$PARALLELISM" = ""
  set -xg PARALLELISM 64
end

if test "$SAN" = "On"
  set PARALLELISM 10
end

echo "Using parallelism $PARALLELISM"

if test "$COMPILER_VERSION" = ""
  set -xg COMPILER_VERSION clang22.1.8
end
echo "Using compiler version $COMPILER_VERSION"

if string match -q 'clang*' -- "$COMPILER_VERSION"
  set -xg CC_NAME clang
  set -xg CXX_NAME clang++
else
  set -xg CC_NAME gcc
  set -xg CXX_NAME g++
end

if test "$OPENSSL_VERSION" = ""
  set -xg OPENSSL_VERSION 3.5
end
echo "Using openssl version $OPENSSL_VERSION"

switch "$ARCH"
  case x86_64
    set -g PRESET_ARCH x64
    set -g TRIPLET x86_64-linux-gnu
  case aarch64 arm64
    set -g PRESET_ARCH arm64
    set -g TRIPLET aarch64-linux-gnu
  case '*'
    echo "fatal, unknown architecture $ARCH"
    exit 1
end

set -xg LAPACK_LIB_PATH "/usr/lib/$TRIPLET/lapack/liblapack.a"
set -xg BLAS_LIB_PATH "/usr/lib/$TRIPLET/libblas.a"

set -l NODE_MODULES_ARGS
if test (string trim "$NODE_MODULES_BUNDLE") = "" -a -e "/node_modules.tar.xz"
  set NODE_MODULES_ARGS -DNODE_MODULES_BUNDLE="/node_modules.tar.xz"
else if test -e "$NODE_MODULES_BUNDLE"
  set NODE_MODULES_ARGS -DNODE_MODULES_BUNDLE="$NODE_MODULES_BUNDLE"
end

## #############################################################################
## release-type build: CMake presets of the nightly packages
## #############################################################################

function presetArgs
  # Everything else (build type, enterprise, static, IPO, target CPU, flags)
  # comes from the preset itself, exactly as in the nightly compile.
  set -l args \
    -G Ninja \
    -DCMAKE_C_COMPILER=$CC_NAME \
    -DCMAKE_CXX_COMPILER=$CXX_NAME \
    -DOPENSSL_ROOT_DIR=/opt \
    -DCMAKE_LIBRARY_PATH=/opt/lib \
    -DLAPACK_LIBRARIES="$LAPACK_LIB_PATH" \
    -DBLAS_LIBRARIES="$BLAS_LIB_PATH" \
    $NODE_MODULES_ARGS

  if test "$MAINTAINER" = "On"
    set args $args -DUSE_MAINTAINER_MODE=On
  end
  # the presets say "nightly"; releases pass "release" from Jenkins
  if test -n "$BUILD_REPO_INFO"
    set args $args -DBUILD_REPO_INFO=$BUILD_REPO_INFO
  end
  if test -n "$ARANGODB_BUILD_DATE"
    set args $args -DARANGODB_BUILD_DATE="$ARANGODB_BUILD_DATE"
  end
  switch "$USE_CCACHE"
    case On
      set args $args -DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache
    case sccache
      # the 4.0 build image has it in /usr/bin, older images in $CCACHEBINPATH
      set -l sc (command -s sccache; or echo $CCACHEBINPATH/sccache)
      set args $args -DCMAKE_C_COMPILER_LAUNCHER=$sc -DCMAKE_CXX_COMPILER_LAUNCHER=$sc
  end
  printf '%s\n' $args
end

# presetBuild <preset> <build dir> <install dir> [extra cmake args...]
function presetBuild
  set -l preset $argv[1]
  set -l builddir $argv[2]
  set -l installdir $argv[3]
  set -l extra $argv[4..-1]

  echo "Configuring with preset $preset in $builddir at "(date)
  echo cmake --preset $preset -B $builddir (presetArgs) $extra
  cmake --preset $preset -B $builddir (presetArgs) $extra >> $INNERWORKDIR/cmakeArangoDB.log 2>&1
  or begin
    echo "cmake failed, see work/cmakeArangoDB.log"
    tail -50 $INNERWORKDIR/cmakeArangoDB.log
    return 1
  end

  echo "Building and installing into $installdir at "(date)", output in work/buildArangoDB.log"
  env DESTDIR=$installdir nice cmake --build $builddir --parallel $PARALLELISM --target install >> $INNERWORKDIR/buildArangoDB.log 2>&1
  or begin
    echo "build failed, see work/buildArangoDB.log"
    tail -100 $INNERWORKDIR/buildArangoDB.log
    return 1
  end
  echo "Finished $preset at "(date)
end

# Relink all executables from the just-packed object files archive with the
# script shipped in it, like the nightly does: proves the relink promise
# (static-linking/LGPL compliance) for every release.
function verifyRelink
  set -l archive $INNERWORKDIR/arangodb4e-linux-object_files_*.tar.gz
  if test (count $archive) -ne 1
    echo "fatal, expected exactly one object files archive, found: $archive"
    return 1
  end
  set -l dir (mktemp -d)
  echo "Verifying that $archive relinks, output in work/relinkObjectFiles.log at "(date)
  tar -xzf $archive -C $dir
  and pushd $dir
  and bash scripts/link_executables.sh > $INNERWORKDIR/relinkObjectFiles.log 2>&1
  or begin
    echo "relink verification: link_executables.sh failed"
    tail -50 $INNERWORKDIR/relinkObjectFiles.log
    popd ; rm -rf $dir
    return 1
  end
  set -l s 0
  for exe in arangod arangodump arangorestore arangosh arangovpack arangoexport arangoimport arangobackup
    if not test -x build/bin/$exe
      echo "relink verification: build/bin/$exe was not produced"
      set s 1
    else if not file -b build/bin/$exe | grep -q "statically linked"
      echo "relink verification: $exe is not statically linked"
      set s 1
    end
  end
  if test $s -eq 0
    build/bin/arangosh --version | sed -n 1p
    and build/bin/arangod --version | sed -n 1p
    or set s 1
  end
  popd
  rm -rf $dir
  if test $s -eq 0
    echo "relink verification OK: all executables rebuilt from the object files archive"
  end
  return $s
end

set -l ROOT $INNERWORKDIR/ArangoDB

if test "$SAN" != "On" -a "$COVERAGE" != "On"
  if test "$ENTERPRISEEDITION" != "On"
    echo "fatal, ArangoDB $ARANGODB_VERSION_MAJOR.$ARANGODB_VERSION_MINOR is built as enterprise edition only"
    exit 1
  end
  # the presets build RelWithDebInfo, the object files archive is named after it
  if test -n "$BUILDMODE" -a "$BUILDMODE" != "RelWithDebInfo"
    echo "fatal, the nightly-package presets build RelWithDebInfo, not $BUILDMODE"
    exit 1
  end

  # Releases (BUILD_REPO_INFO=release from Jenkins) use the release-package-*
  # presets where the source has them; they differ from nightly-package-* only
  # in BUILD_REPO_INFO. Older sources: nightly-package-* plus
  # -DBUILD_REPO_INFO=release on the command line (presetArgs), same result.
  set -l kind nightly
  if test "$BUILD_REPO_INFO" = "release"; and grep -q '"name": "release-package-'$PRESET_ARCH'"' $ROOT/CMakePresets.json
    set kind release
  end
  set -l preset $kind-package-$PRESET_ARCH
  if test "$FIPS" = "On"
    if test "$MAINTAINER" = "On"
      echo "fatal, FIPS builds are non-maintainer builds"
      exit 1
    end
    set preset $preset-fips
  end

  setupCcacheBinPath ubuntu
  and setupCcache ubuntu
  and cleanBuildDirectory
  and cd $ROOT
  and rm -f $INNERWORKDIR/cmakeArangoDB.log $INNERWORKDIR/buildArangoDB.log
  and TT_init
  and presetBuild $preset $ROOT/build $ROOT/build/install $argv
  and TT_cmake
  and if test "$SKIP_MAKE" = "On"
    echo "SKIP_MAKE is not supported for preset builds, ignored"
  end
  and echo "Fetching starter and rclone (VERSIONS) into the install tree"
  and env EDITION=enterprise ARCH=$ARCH bash scripts/packaging/fetch-aux-binaries.sh
  and if test "$MAINTAINER" != "On" -a "$FIPS" != "On"
    echo "Packing object files"
    # "for" (unlike rm) accepts a wildcard without matches, the usual case
    and for old in $INNERWORKDIR/arangodb4e-linux-object_files_*.tar.gz
          rm -f $old
        end
    and env BUILD_DIR=build BUILDMODE=RelWithDebInfo PACKAGES_OUT=$INNERWORKDIR bash scripts/packaging/pack-object-files.sh
    and verifyRelink
  end
  and TT_make
  and shutdownCcache
  and TT_strip
  and echo "Finished at "(date)
  exit $status
end

## #############################################################################
## sanitizer and coverage builds (not covered by the presets)
## #############################################################################

set -l pie ""

if test "$STATIC_EXECUTABLES" = ""
  set -xg STATIC_EXECUTABLES On
end

set -g FULLARGS $argv \
 -DCMAKE_BUILD_TYPE=$BUILDMODE \
 -DCMAKE_INSTALL_PREFIX=/ \
 -DSTATIC_EXECUTABLES=$STATIC_EXECUTABLES \
 -DUSE_ENTERPRISE=$ENTERPRISEEDITION \
 -DUSE_MAINTAINER_MODE=$MAINTAINER \
 -DCMAKE_LIBRARY_PATH="/opt/lib" \
 -DOPENSSL_ROOT_DIR=/opt \
 -DUSE_STRICT_OPENSSL_VERSION=$USE_STRICT_OPENSSL \
 -DBUILD_REPO_INFO=$BUILD_REPO_INFO \
 -DARANGODB_BUILD_DATE="$ARANGODB_BUILD_DATE" \
 -DLAPACK_LIBRARIES="$LAPACK_LIB_PATH" \
 -DBLAS_LIBRARIES="$BLAS_LIB_PATH" \
 -DUSE_V8="Off" \
 -DUSE_FRONTEND="Off" \
 -DCMAKE_EXE_LINKER_FLAGS="-Wl,--build-id=sha1 $pie -fno-stack-protector -fuse-ld=lld -fopenmp=libomp -L/opt/omp -llapack -lgfortran" \
 -DCMAKE_SHARED_LINKER_FLAGS="-fuse-ld=lld" \
 $NODE_MODULES_ARGS

if test "$MAINTAINER" != "On"
  set -g FULLARGS $FULLARGS \
    -DUSE_CATCH_TESTS=Off \
    -DUSE_GOOGLE_TESTS=Off
end

if test "$SAN" = "On"
  # Suppress leaks detection only during building
  set -gx SAN_OPTIONS "detect_leaks=0"
  set -l SANITIZERS "-fsanitize=address -fsanitize=undefined -fsanitize=float-divide-by-zero -fsanitize=leak -fsanitize-address-use-after-return=never"
  if test "$SAN_MODE" = "TSan"
    set SANITIZERS "-fsanitize=thread"
  end
  set -g FULLARGS $FULLARGS \
   -DUSE_JEMALLOC=Off \
   -DCMAKE_C_FLAGS="-pthread $SANITIZERS -fno-sanitize=alignment" \
   -DCMAKE_CXX_FLAGS="-pthread $SANITIZERS -fno-sanitize=vptr -fno-sanitize=alignment" \
   -DBASE_LIBS="-pthread"
else
  echo "Building with LCOV Coverage"
  set -g FULLARGS $FULLARGS \
    -DUSE_JEMALLOC=$JEMALLOC_OSKAR \
    -DCMAKE_C_FLAGS="$pie -fno-stack-protector -fprofile-instr-generate -fcoverage-mapping -mllvm -runtime-counter-relocation --coverage" \
    -DCMAKE_CXX_FLAGS="$pie -fno-stack-protector -fprofile-instr-generate -fcoverage-mapping -mllvm -runtime-counter-relocation --coverage" \
    -DCMAKE_LD_FLAGS="$pie -fno-stack-protector -fprofile-instr-generate -fcoverage-mapping -mllvm -runtime-counter-relocation --coverage" \
    -DUSE_COVERAGE=ON
end

if test "$MINIMAL_DEBUG_INFO" = "On"
  set -g FULLARGS $FULLARGS \
    -DUSE_MINIMAL_DEBUGINFO=On
end

# the same targets as the presets: haswell on x86-64, graviton2 on arm64
if test "$PRESET_ARCH" = "arm64"
  set -g FULLARGS $FULLARGS -DTARGET_ARCHITECTURE="graviton2" -DASM_OPTIMIZATIONS=Off -DUSE_IPO=Off
else
  set -g FULLARGS $FULLARGS -DTARGET_ARCHITECTURE="haswell"
end

setupCcacheBinPath ubuntu
and setupCcache ubuntu
and cleanBuildDirectory
and cd $INNERWORKDIR/ArangoDB/build
and TT_init
and cmakeCcache
and runCmake
and TT_cmake
and if test "$SKIP_MAKE" = "On"
  echo "Finished cmake at "(date)", skipping build"
else
  echo "Finished cmake at "(date)", now starting build"
  and set -xg DESTDIR (pwd)/install
  and runMake install
  and TT_make
  and installTargets
  and echo "Finished at "(date)
  and shutdownCcache
  and TT_strip
end
