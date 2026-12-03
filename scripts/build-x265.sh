#!/bin/zsh
# Builds a static universal (arm64 + x86_64) libx265 into vendor/x265.
# Needs: git, cmake, nasm (for the x86_64 assembly).
set -e
cd "$(dirname "$0")/.."
X265_TAG=4.2
ROOT=$PWD/vendor
SRC=$ROOT/src/x265
OUT=$ROOT/x265

if [ ! -d $SRC ]; then
  git clone --depth 1 --branch $X265_TAG https://bitbucket.org/multicoreware/x265_git.git $SRC
fi

for arch in arm64 x86_64; do
  B=$ROOT/build/x265-$arch
  rm -rf $B && mkdir -p $B
  cmake -S $SRC/source -B $B -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=Darwin \
    -DCMAKE_SYSTEM_PROCESSOR=$arch \
    -DCMAKE_OSX_ARCHITECTURES=$arch \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DCMAKE_C_FLAGS="-arch $arch" -DCMAKE_CXX_FLAGS="-arch $arch" -DCMAKE_ASM_FLAGS="-arch $arch" \
    -DENABLE_SHARED=OFF -DENABLE_CLI=OFF -DENABLE_LIBNUMA=OFF > $B.log
  # x265's aarch64 asm rules don't pass -arch, so run make natively for that slice.
  MACOSX_DEPLOYMENT_TARGET=14.0 arch -$arch make -C $B -j $(sysctl -n hw.ncpu) >> $B.log
done

rm -rf $OUT && mkdir -p $OUT/lib $OUT/include
lipo -create $ROOT/build/x265-arm64/libx265.a $ROOT/build/x265-x86_64/libx265.a -output $OUT/lib/libx265.a
cp $SRC/source/x265.h $ROOT/build/x265-arm64/x265_config.h $OUT/include/
cp $SRC/COPYING $OUT/COPYING
echo "libx265 $X265_TAG -> $OUT"
