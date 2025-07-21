#!/bin/bash

#
#  Script to build rlottie static library as XCFramework.
#
#  Created by Oleg Komaristov <oleg.komaristov@mobiline.com>
#  Copyright © 2025 MobiLine. All rights reserved.
#

declare -r symbols_list="$( cd -- "$(/usr/bin/dirname "$0")" >/dev/null 2>&1 ; pwd -P )/symbols_to_rename.txt"
declare -r work_dir="/private/tmp/tmp.$(uuidgen)"

version="${1:-0.2.1}"

function get_min_sdk {
	local platform="$1"
	local out_var="$2"
	local pattern=""
	case $platform in
		ios-simulator|iphoneos)
			pattern="ios"
			;;
		macos)
			pattern="macos"
			;;
	esac
	local package_path="$(find "$current" -name 'Package.swift' -print -quit)"
	if [ -z "$package_path" ] || [ ! -s "$package_path" ]; then
		>&2 echo "Error: Unable to find Package.swift to read min SDK for '$platform' platform"
		return 1
	fi
	min_sdk="$(grep -i -m 1 "$pattern" "$package_path" | sed -E 's/.*v([[:digit:]]+).*/\1/')"
	[ -z "$min_sdk" ] \
		&& >&2 echo "Error: Unable to read minimum SDK for '$platform' platform from '$package_path'" \
		&& return 1
	eval "$out_var=$min_sdk"
	return 0
}

function create_dir {
	[ -d "$1" ] && rm -rf "$1"
	[ -d "$1" ] && return 1
	mkdir "$1" && chown :staff "$1" && chmod g+rw "$1" && return 0
	return 1
}

create_dir "$work_dir" || exit 1
echo "prepearing r-lottie build (work dir '$work_dir')..."

declare -r license_file_name="LICENSE.md"

function create_license_file {
	local target_path="$1"
	if [ ! -d "$target_path" ] && [ -d "$(dirname "$target_path")" ]; then
		target_path="$(dirname "$target_path")/$license_file_name"
	elif [ -d "$target_path" ]; then
		target_path="$target_path/$license_file_name"
	else
		>&2 echo "Error: Unable to create license file at '$target_path'"
		return 1
	fi
	cat <<EOF >"$target_path"
# rlotties

## AUTHORS

$(cat AUTHORS)

$(cat licenses/COPYING.MIT)
EOF
	return 0
}

function rename_mzip_symbols {
	local zip_dir="$(find src -name 'zip' -type d -print -quit | tr -d '\n')"
	[ -z "$zip_dir" ] \
		&& >&2 echo "Error: Can't locate mini-zip sources" \
		&& return 1
	local loader="$(find src -name 'lottieloader.cpp' -print -quit | tr -d '\n')"
	[ -z "$loader" ] \
		&& >&2 echo "Error: Can't locate lottieloader.cpp file" \
		&& return 1
	loader="$(realpath "$loader")"
	( cd "$zip_dir"; \
		files=($(find -E . -iregex '\./.*\.(h|cpp)' | xargs)); \
		cat "$symbols_list" | while IFS= read -r symbol; do
			sed -i '' -Ee "s/^${symbol}/rl_${symbol}/g" -e "s/([^_]+)${symbol}/\1rl_$symbol/g" ${files[*]} "$loader"
	done )
}

function get_sources {
	local current="$(pwd)"
	cd "$work_dir"
	git clone --depth=1 --branch v${version} 'https://github.com/oleg-komaristov-mobiline/rlottie.git' >git.log 2>&1 \
		&& cd rlottie
	[ $? -ne 0 ] \
		&& >&2 echo "Error: Unable to get rlottie sources." \
		&& >&2 cat "git.log" \
		&& return 1
	rm "git.log" >/dev/null 2>&1

	rename_mzip_symbols
	[ $? -ne 0 ] \
		&& >&2 echo "Error: Unable to rename mini-zip symbols to prevent collisions." \
		&& return 1
	return 0
}

function architectures {
	local platform="$1"
	local out_var="$2"
	local result=()
	case $platform in
		macos|ios-simulator)
			result=("arm64" "x86_64")
			;;
		iphoneos)
			result=("arm64")
			;;
		*)
			>&2 echo "Error: Unknown platform '$platform'"
			return 1
			;;
	esac
	eval "$out_var=(${result[*]})"
	return 0
}

function create_binary {
	local platform="$1"
	local cmake_options=()
	local extra_build_opt=""
	archs=""; min_sdk=""
	architectures "$platform" archs || return 1
	get_min_sdk "$platform" min_sdk || return 1
	cmake_options+=("-DCMAKE_OSX_DEPLOYMENT_TARGET=$min_sdk")
	cmake_options+=("-DCMAKE_OSX_ARCHITECTURES=$(echo "${archs[*]}" | sed -E 's/[[:blank:]]+/;/g')")
	case $platform in
		macos)
			;;
		ios-simulator)
			cmake_options+=("-DCMAKE_SYSTEM_NAME=iOS")
			extra_build_opt="-sdk iphonesimulator"
			;;
		iphoneos)
			cmake_options+=("-DCMAKE_SYSTEM_NAME=iOS")
			;;
	esac
	mkdir "$platform" && cd "$platform"
	cmake -GXcode -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
		-DCMAKE_XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH=NO \
		-DBUILD_SHARED_LIBS=OFF \
		${cmake_options[*]} .. >cmake.log 2>&1 \
	&& cmake --build . --config Release \
		--target rlottie -- $extra_build_opt >>cmake.log 2>&1
	[ $? -ne 0 ] \
		&& >&2 echo "Error: Unable to build rlottie $version for $platform" \
		&& >&2 cat "cmake.log" \
		&& return 1
	cd ..
	return 0
}

function create_headers {
	local target_path="$1"
	mkdir -p "$target_path/Modules" || return 1
	cp -c inc/rlottie.h $target_path \
		&& cat <<EOF >$target_path/Modules/module.modulemap
module rlottie {
	header "../rlottie.h"
	export *
}
EOF
	return 0
}

function create_xcframework {
	create_headers "tmp_include" || return 1
	local platforms=()
	for platform in `find -E . -regex '.*(/)?(iphoneos|ios-simulator|macos)($|/.*)' -maxdepth 1`; do
		local bin="$(find -E $platform -iregex '(\./)?[^/]+/release(-.*)?/librlottie.a' -print -quit | tr -d '\n')"
		[ -z "$bin" ] \
			&& >&2 echo "Binary not found for '$platform' platform" \
			&& return 1
		platforms+=("-library "$bin" -headers tmp_include")
	done
	local result=0
	xcodebuild -create-xcframework -output "$work_dir/rlottie.xcframework" \
		${platforms[*]} >xcodebuild.log 2>&1
	[ $? -ne 0 ] \
		&& >&2 echo "Error: Unable to create xcframework." \
		&& cat xcodebuild.log \
		&& result=1
	rm xcodebuild.log
	return $result
}

function create_artifactbundle {
	create_headers "tmp_include" || return 1
	local base_dir="rlottie.artifactbundle"
	find -E . -regex '.*(/)?(iphoneos|ios-simulator|macos)($|/.*)' -maxdepth 1 | while IFS= read -r platform; do
		archs=""
		dirname="rlottie-$version-${platform}"
		mkdir -p "$base_dir/$dirname/bin"
		cp -c "$platform/librlottie.a" "$base_dir/$dirname/bin"
		cp -rc "$tmp_include" "$base_dir/$dirname/include"
	done
	return 0
}

[ $? -ne 0 ] \
	&& >&2 echo "Error: CMake is required to build the 'rlottie'" \
	&& return 1
current="$(pwd)"
cd "$work_dir"

result=1
get_sources \
	&& create_binary macos \
	&& create_binary ios-simulator \
	&& create_binary iphoneos \
	&& create_xcframework \
	&& create_license_file "$work_dir/rlottie.xcframework" \
	&& result=0
if [ $result -eq 0 ]; then
	[ -d "$current/rlottie.xcframework" ] \
		&& rm -rf "$current/rlottie.xcframework"
	mv "$work_dir/rlottie.xcframework" "$current"
fi
rm -rf "$work_dir"
exit $result

