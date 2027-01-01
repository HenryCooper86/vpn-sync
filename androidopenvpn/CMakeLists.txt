# libvpnsync-openvpn.so: OpenVPN's client core and the thin way in from Java. Called by build.sh, which says where
# SOURCES (openvpn3, asio) and OPENSSL (include, lib) are.
cmake_minimum_required(VERSION 3.22)
project(vpnsync-openvpn C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
option(OVPN_LOG "for trying it only: the core's own messages go to logcat, with what they quote of the profile" OFF)

add_library(vpnsync-openvpn SHARED
	jni/openvpn.cpp
	${SOURCES}/openvpn3/client/ovpncli.cpp
	${SOURCES}/openvpn3/openvpn/crypto/data_epoch.cpp)
set_source_files_properties(jni/openvpn.cpp PROPERTIES COMPILE_OPTIONS "-Wall;-Wextra;-Werror")
target_include_directories(vpnsync-openvpn SYSTEM PRIVATE ${SOURCES}/openvpn3/client ${SOURCES}/openvpn3 ${SOURCES}/asio/asio/include ${OPENSSL}/include)
# No HAVE_LZ4 and no HAVE_JSONCPP: neither is there. xkey is for keys kept somewhere else than in the profile.
# OPENVPN_OVPNCLI_SINGLE_THREAD does one thing in this version (client/ovpncli.cpp): connect() doesn't block every signal on
# its thread. That one calls into Java, and Android's runtime works with signals there (null checks, stack overflows): blocked,
# the first one would end the app. Go's runtime, which is in the same process, is content with either.
target_compile_definitions(vpnsync-openvpn PRIVATE USE_OPENSSL USE_ASIO ASIO_STANDALONE DISABLE_XKEY_PROVIDER
	OPENVPN_OVPNCLI_SINGLE_THREAD OPENVPN_CORE_API_VISIBILITY_HIDDEN $<$<BOOL:${OVPN_LOG}>:OVPN_LOG>)
# Small, for it's no slower that way as far as could be measured (README.md). OpenSSL is built with -O2.
set(SMALL -Oz -flto CACHE STRING "how it's made small")
target_compile_options(vpnsync-openvpn PRIVATE ${SMALL} -g0 -fexceptions -frtti -fvisibility=hidden -fvisibility-inlines-hidden
	-ffunction-sections -fdata-sections -fstack-protector-strong
	"-ffile-prefix-map=${SOURCES}/=" "-ffile-prefix-map=${CMAKE_SOURCE_DIR}/=" "-ffile-prefix-map=${OPENSSL}/=")
set(SMALL_LINK -Wl,--icf=safe -Wl,--pack-dyn-relocs=android CACHE STRING "the same, for the linker")
target_link_options(vpnsync-openvpn PRIVATE ${SMALL} ${SMALL_LINK} -Wl,-z,max-page-size=16384 -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,-z,defs
	"-Wl,--version-script=${CMAKE_SOURCE_DIR}/jni/exports.txt")
set_target_properties(vpnsync-openvpn PROPERTIES LINK_DEPENDS "${CMAKE_SOURCE_DIR}/jni/exports.txt")
target_link_libraries(vpnsync-openvpn PRIVATE ${OPENSSL}/lib/libssl.a ${OPENSSL}/lib/libcrypto.a $<$<BOOL:${OVPN_LOG}>:log>)
