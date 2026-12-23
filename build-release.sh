#!/bin/bash
#
# Builds the Linux module and packs release/reapi-bin-<version>.zip, with the notes of the release in release/notes.md.
# It runs in a container of Debian 11: the official builds of ReAPI are made there, so this is the same toolchain.
#
#   docker run --rm -v "$PWD:/src" debian:11-slim bash /src/build-release.sh
#
# From Git Bash on Windows with MSYS_NO_PATHCONV=1 in front of it.
set -euo pipefail

SRC=$(cd "$(dirname "$0")" && pwd)
BUILD=/tmp/build

echo "==== tools"
export DEBIAN_FRONTEND=noninteractive
# Debian 11 is only in the archive any more, and its security updates are taken from their last complete snapshot.
# The snapshot needs https, so the certificates come first
security="deb https://snapshot-cloudflare.debian.org/archive/debian-security/20260831T000000Z bullseye-security main"
cat > /etc/apt/sources.list <<-END
	deb http://archive.debian.org/debian bullseye main
	deb http://archive.debian.org/debian bullseye-updates main
END
apt_update() { apt-get -o Acquire::Check-Valid-Until=false -o Acquire::Retries=5 update -qq; }
apt_install() { apt-get -o Acquire::Retries=5 install -y -qq "$@" > /dev/null; }
for attempt in 1 2 3; do
	if apt_update && apt_install --no-install-recommends ca-certificates &&
		echo "$security" > /etc/apt/sources.list.d/bullseye-security.list &&
		apt_update && apt_install gcc-multilib g++-multilib build-essential libc6-dev libc6-dev-i386 git cmake g++ gcc zip; then
		break
	fi
	[ "$attempt" -lt 3 ] || exit 1
	sleep $((attempt * 20))
done

echo "==== build"
# the folder belongs to somebody else than the container's user, and Windows keeps no file modes
git config --global --add safe.directory "$SRC"
git config --global core.fileMode false
CC=gcc CXX=g++ cmake -S "$SRC" -B "$BUILD"
cmake --build "$BUILD" -j"$(nproc)"

# the build wrote it, the last number is the number of commits
version=$(sed -n 's/^#define APP_VERSION_STRD "\([^"]*\)".*/\1/p' "$SRC/reapi/version/appversion.h")
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
	echo "reapi/version/appversion.h has no version of four numbers: '$version'"
	exit 1
fi
echo "version $version"

echo "==== check of the module"
module="$BUILD/reapi/reapi_amxx_i386.so"
readelf -h "$module" | grep "Intel 80386"
for function in AMXX_Query AMXX_Attach AMXX_Detach AMXX_PluginsLoaded GiveFnptrsToDll Meta_Query Meta_Attach Meta_Detach; do
	nm -D --defined-only "$module" | grep " T $function\(@.*\)\?$" || { echo "$function is not exported"; exit 1; }
done
ldd -r "$module" > "$BUILD/ldd.txt" 2>&1
if grep -i "undefined symbol\|not found" "$BUILD/ldd.txt"; then
	exit 1
fi
bash "$SRC/reapi/version/glibc_test.sh" "$module"

echo "==== package"
folder="$BUILD/package/addons/amxmodx"
mkdir -p "$folder/modules" "$SRC/release"
cp -r "$SRC/reapi/extra/amxmodx/." "$folder/"
cp "$SRC/reapi/version/reapi_version.inc" "$folder/scripting/include/"
cp "$module" "$folder/modules/"
chmod 755 "$folder/modules/reapi_amxx_i386.so"
rm -f "$SRC/release/"*
(cd "$BUILD/package" && zip -qr "$SRC/release/reapi-bin-$version.zip" addons)
(cd "$SRC/release" && sha256sum *.zip > SHA256SUMS && cat SHA256SUMS)
echo "$version" > "$SRC/release/version"

echo "==== notes"
commit=$(git -C "$SRC" rev-parse HEAD)
# the tag of this version is there already when a run is repeated
previous=$(git -C "$SRC" describe --tags --abbrev=0 --exclude "$version" 2> /dev/null || true)
if [ -n "$previous" ]; then
	title="Commits since $previous:"
	range=("$previous..HEAD")
else
	title="The last commits:"
	range=(-20 HEAD)
fi
# in a code block, so that a @name or a #123 of a commit mentions and links nobody
{
	echo "Linux build of commit $commit, without the Windows files."
	echo
	echo "$title"
	echo
	echo '```'
	git -C "$SRC" log --format='%h %s' "${range[@]}" -- | tr -d '\r'
	echo '```'
} > "$SRC/release/notes.md"
cat "$SRC/release/notes.md"
