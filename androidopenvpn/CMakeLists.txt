# libvpnsync-openvpn.so: OpenVPN's client core and the thin way in from Java. Called by build.sh, which says where
# SOURCES (openvpn3, asio) and OPENSSL (include, lib) are.
cmake_minimum_required(VERSION 3.22)
project(vpnsync-openvpn C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
option(OVPN_LOG "for trying it only: the core's own messages go to logcat" OFF)

add_library(vpnsync-openvpn SHARED
	jni/openvpn.cpp
	${SOURCES}/openvpn3/client/ovpncli.cpp
	${SOURCES}/openvpn3/openvpn/crypto/data_epoch.cpp)
target_include_directories(vpnsync-openvpn PRIVATE ${SOURCES}/openvpn3/client)
target_include_directories(vpnsync-openvpn SYSTEM PRIVATE ${SOURCES}/openvpn3 ${SOURCES}/asio/asio/include ${OPENSSL}/include)
# No HAVE_LZ4 and no HAVE_JSONCPP: neither is there. xkey is for keys kept somewhere else than in the profile.
# OPENVPN_OVPNCLI_SINGLE_THREAD does one thing in this version (client/ovpncli.cpp): connect() doesn't block every signal on
# its thread. It's a thread of Java's and calls back into it, and Android's runtime works with signals (null checks).
target_compile_definitions(vpnsync-openvpn PRIVATE USE_OPENSSL USE_ASIO ASIO_STANDALONE DISABLE_XKEY_PROVIDER
	OPENVPN_OVPNCLI_SINGLE_THREAD OPENVPN_CORE_API_VISIBILITY_HIDDEN $<$<BOOL:${OVPN_LOG}>:OVPN_LOG>)
target_compile_options(vpnsync-openvpn PRIVATE -O2 -g0 -fexceptions -frtti -fvisibility=hidden -fvisibility-inlines-hidden
	-ffunction-sections -fdata-sections -fstack-protector-strong
	"-ffile-prefix-map=${SOURCES}/=" "-ffile-prefix-map=${CMAKE_SOURCE_DIR}/=" "-ffile-prefix-map=${OPENSSL}/=")
target_link_options(vpnsync-openvpn PRIVATE -Wl,-z,max-page-size=16384 -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,-z,defs
	"-Wl,--version-script=${CMAKE_SOURCE_DIR}/jni/exports.txt")
target_link_libraries(vpnsync-openvpn PRIVATE ${OPENSSL}/lib/libssl.a ${OPENSSL}/lib/libcrypto.a $<$<BOOL:${OVPN_LOG}>:log>)
