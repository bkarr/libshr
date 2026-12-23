#!/bin/sh
# Build libshr and make its release archive for this machine and C library,
# dist/libshr-<version>-<arch>-linux-<gnu|musl>.tar.gz, with its SHA-256 sum
# (docs/RELEASING.md). Then unpack the archive and build and run a program
# against each of the two libraries in it.

set -eu
cd "$(dirname "$0")/.."

fail() { echo "dist: $*" >&2; exit 1; }

version=$(cat VERSION)
arch=$(uname -m)
case "$(gcc -dumpmachine)" in
    *musl*) libc=musl ;;
    *)      libc=gnu ;;
esac
name=libshr-$version-$arch-linux-$libc

make all

# GCC calls libatomic for a 16 byte compare and exchange unless told not to,
# and on musl that takes a lock private to the process (see DWCAS).
if [ "$arch" = x86_64 ] &&
   nm lib/libshr.a | grep -q '__atomic_compare_exchange_16'; then
    fail "libshr.a calls __atomic_compare_exchange_16, not cmpxchg16b"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
top=$tmp/$name
mkdir -p "$top/bin" "$top/include" "$top/lib" "$top/docs" dist

install -m 755 sharedq/sharedq sharedmap/sharedmap sharedsl/sharedsl "$top/bin"
install -m 644 include/*.h "$top/include"
install -m 644 lib/libshr.a "$top/lib"
install -m 755 lib/libshr.so "$top/lib"
install -m 644 README.md CHANGELOG.md LICENSE VERSION "$top"
install -m 644 docs/DESIGN.md "$top/docs"

# In name order and owned by root, whoever builds it.
tar -C "$tmp" --sort=name --owner=0 --group=0 --numeric-owner \
    -czf "dist/$name.tar.gz" "$name"
( cd dist && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256" )

mkdir "$tmp/try"
( cd dist && sha256sum -c "$name.tar.gz.sha256" )
tar -C "$tmp/try" -xzf "dist/$name.tar.gz"
got=$tmp/try/$name
cat > "$tmp/try.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <shared_q.h>
#include <shared_map.h>
#include <shared_skiplist.h>

int main( void )
{
    char name[ 64 ];
    shr_q_s *q = NULL;
    void *buffer = NULL;
    size_t size = 0;

    snprintf( name, sizeof(name), "libshr_dist_%ld", (long) getpid() );
    if ( shr_q_create( &q, name, 1, SQ_READWRITE ) != SH_OK ) return 1;
    sh_status_e added = shr_q_add( q, "item", 5 );
    sq_item_s item = shr_q_remove( q, &buffer, &size );
    int ok = added == SH_OK && item.status == SH_OK && item.length == 5 &&
             memcmp( item.value, "item", 5 ) == 0;
    shr_q_destroy( &q );
    return !ok;
}
C
gcc -I"$got/include" "$tmp/try.c" -o "$tmp/try-static" \
    -L"$got/lib" -l:libshr.a -lrt -lpthread -latomic
gcc -I"$got/include" "$tmp/try.c" -o "$tmp/try-shared" \
    -L"$got/lib" -lshr -lrt -lpthread -latomic
"$tmp/try-static" || fail "a program linked with the archive's libshr.a fails"
LD_LIBRARY_PATH=$got/lib "$tmp/try-shared" ||
    fail "a program linked with the archive's libshr.so fails"
for u in sharedq sharedmap sharedsl; do
    "$got/bin/$u" list > /dev/null || fail "$u in the archive does not run"
done

cat "dist/$name.tar.gz.sha256"
