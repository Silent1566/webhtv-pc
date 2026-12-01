# Pinned MDK SDK (libmdk) deployment for the FVP plugin (Windows x64).
#
# fvp 0.40.0 downloads its native SDK from a mutable SourceForge nightly URL and
# extracts it inside its own package directory (cmake/deps.cmake). This file pins
# the exact official release archive recorded in scripts/mdk-sdk.lock.json, points
# fvp at the locally prepared copy through its documented FVP_DEPS_URL /
# FVP_DEPS_SHA256 options, and fails the configure step when that cache is
# missing, corrupt, or already pinned to something else. Native builds therefore
# never fetch a floating SDK, even when the preparation script was not run by
# hand.

include_guard(GLOBAL)

if(CMAKE_VERSION VERSION_LESS 3.19)
  message(FATAL_ERROR "The MDK SDK pin is read with string(JSON), which requires CMake >= 3.19 (found ${CMAKE_VERSION})")
endif()

get_filename_component(WEBHTV_REPO_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
set(WEBHTV_MDK_SDK_PLATFORM "windows-x64")
set(WEBHTV_MDK_SDK_LOCK_FILE "${WEBHTV_REPO_ROOT}/scripts/mdk-sdk.lock.json" CACHE FILEPATH
  "MDK SDK pin file. Build input, not user configuration")
set(WEBHTV_MDK_SDK_PREPARE_SCRIPT "${WEBHTV_REPO_ROOT}/scripts/prepare_mdk_sdk.ps1")
set(WEBHTV_MDK_SDK_CACHE_DIR "${WEBHTV_REPO_ROOT}/.local/mdk-sdk" CACHE PATH
  "Prepared MDK SDK cache (scripts/prepare_mdk_sdk.ps1). Build input, not user configuration")

if(NOT EXISTS "${WEBHTV_MDK_SDK_LOCK_FILE}")
  message(FATAL_ERROR "MDK SDK lock file is missing: ${WEBHTV_MDK_SDK_LOCK_FILE}")
endif()
file(READ "${WEBHTV_MDK_SDK_LOCK_FILE}" WEBHTV_MDK_SDK_LOCK)

string(JSON WEBHTV_MDK_SDK_VERSION GET "${WEBHTV_MDK_SDK_LOCK}" sdk version)
string(JSON WEBHTV_MDK_SDK_EXTRACT_ROOT GET "${WEBHTV_MDK_SDK_LOCK}" sdk extractRoot)
string(JSON WEBHTV_MDK_SDK_EXTRACT_MARKER GET "${WEBHTV_MDK_SDK_LOCK}" sdk extractMarker)
string(JSON WEBHTV_MDK_SDK_VERSION_HEADER GET "${WEBHTV_MDK_SDK_LOCK}" sdk versionHeader)
string(JSON WEBHTV_MDK_SDK_ARCHIVE_NAME GET "${WEBHTV_MDK_SDK_LOCK}" platforms "${WEBHTV_MDK_SDK_PLATFORM}" stagedName)
string(JSON WEBHTV_MDK_SDK_ARCHIVE_SHA256 GET "${WEBHTV_MDK_SDK_LOCK}" platforms "${WEBHTV_MDK_SDK_PLATFORM}" sha256)
string(JSON WEBHTV_MDK_SDK_ARCHIVE_SIZE GET "${WEBHTV_MDK_SDK_LOCK}" platforms "${WEBHTV_MDK_SDK_PLATFORM}" size)
string(TOLOWER "${WEBHTV_MDK_SDK_ARCHIVE_SHA256}" WEBHTV_MDK_SDK_ARCHIVE_SHA256)

# fvp appends mdk-sdk-windows.7z for 32-bit targets and would then fall back to
# its nightly default; only the x64 archive is pinned here.
if(DEFINED CMAKE_CXX_COMPILER_ARCHITECTURE_ID AND NOT CMAKE_CXX_COMPILER_ARCHITECTURE_ID MATCHES "[xX]64")
  message(FATAL_ERROR "MDK SDK ${WEBHTV_MDK_SDK_VERSION} is pinned for windows-x64 only, but the C++ compiler targets '${CMAKE_CXX_COMPILER_ARCHITECTURE_ID}'")
endif()
if(DEFINED CMAKE_GENERATOR_PLATFORM AND NOT CMAKE_GENERATOR_PLATFORM STREQUAL "" AND NOT CMAKE_GENERATOR_PLATFORM STREQUAL "x64")
  message(FATAL_ERROR "MDK SDK ${WEBHTV_MDK_SDK_VERSION} is pinned for windows-x64 only, but the generator platform is '${CMAKE_GENERATOR_PLATFORM}'")
endif()

set(WEBHTV_MDK_SDK_ARCHIVE "${WEBHTV_MDK_SDK_CACHE_DIR}/${WEBHTV_MDK_SDK_ARCHIVE_NAME}")
set(WEBHTV_MDK_SDK_DIR "${WEBHTV_MDK_SDK_CACHE_DIR}/extracted/${WEBHTV_MDK_SDK_PLATFORM}")

if(NOT EXISTS "${WEBHTV_MDK_SDK_ARCHIVE}")
  message(FATAL_ERROR "MDK SDK ${WEBHTV_MDK_SDK_VERSION} is not prepared: ${WEBHTV_MDK_SDK_ARCHIVE} is missing.\nRun: pwsh -NoProfile -File ${WEBHTV_MDK_SDK_PREPARE_SCRIPT}")
endif()

file(SHA256 "${WEBHTV_MDK_SDK_ARCHIVE}" WEBHTV_MDK_SDK_ACTUAL_SHA256)
string(TOLOWER "${WEBHTV_MDK_SDK_ACTUAL_SHA256}" WEBHTV_MDK_SDK_ACTUAL_SHA256)
if(NOT WEBHTV_MDK_SDK_ACTUAL_SHA256 STREQUAL WEBHTV_MDK_SDK_ARCHIVE_SHA256)
  message(FATAL_ERROR "MDK SDK archive does not match the pin in ${WEBHTV_MDK_SDK_LOCK_FILE}\n  archive:  ${WEBHTV_MDK_SDK_ARCHIVE}\n  expected: ${WEBHTV_MDK_SDK_ARCHIVE_SHA256}\n  actual:   ${WEBHTV_MDK_SDK_ACTUAL_SHA256}\nRe-run: pwsh -NoProfile -File ${WEBHTV_MDK_SDK_PREPARE_SCRIPT}")
endif()
file(SIZE "${WEBHTV_MDK_SDK_ARCHIVE}" WEBHTV_MDK_SDK_ACTUAL_SIZE)
if(NOT WEBHTV_MDK_SDK_ACTUAL_SIZE EQUAL WEBHTV_MDK_SDK_ARCHIVE_SIZE)
  message(FATAL_ERROR "MDK SDK archive size does not match the pin (expected ${WEBHTV_MDK_SDK_ARCHIVE_SIZE} bytes, found ${WEBHTV_MDK_SDK_ACTUAL_SIZE}). Re-run: pwsh -NoProfile -File ${WEBHTV_MDK_SDK_PREPARE_SCRIPT}")
endif()

if(NOT EXISTS "${WEBHTV_MDK_SDK_DIR}/${WEBHTV_MDK_SDK_EXTRACT_MARKER}")
  message(FATAL_ERROR "MDK SDK cache is not extracted: ${WEBHTV_MDK_SDK_DIR}/${WEBHTV_MDK_SDK_EXTRACT_MARKER} is missing.\nRun: pwsh -NoProfile -File ${WEBHTV_MDK_SDK_PREPARE_SCRIPT}")
endif()

# The extracted tree must be the pinned release, not just any SDK that happens
# to sit in the cache directory.
file(STRINGS "${WEBHTV_MDK_SDK_DIR}/${WEBHTV_MDK_SDK_VERSION_HEADER}" WEBHTV_MDK_SDK_VERSION_LINES
  REGEX "^#define MDK_(MAJOR|MINOR|MICRO) +")
set(WEBHTV_MDK_SDK_FOUND_VERSION "")
foreach(PART MAJOR MINOR MICRO)
  set(VALUE "")
  foreach(LINE IN LISTS WEBHTV_MDK_SDK_VERSION_LINES)
    if(LINE MATCHES "^#define MDK_${PART} +([0-9]+)")
      set(VALUE "${CMAKE_MATCH_1}")
    endif()
  endforeach()
  if(VALUE STREQUAL "")
    message(FATAL_ERROR "Cannot read MDK_${PART} from ${WEBHTV_MDK_SDK_DIR}/${WEBHTV_MDK_SDK_VERSION_HEADER}")
  endif()
  if(WEBHTV_MDK_SDK_FOUND_VERSION STREQUAL "")
    set(WEBHTV_MDK_SDK_FOUND_VERSION "${VALUE}")
  else()
    set(WEBHTV_MDK_SDK_FOUND_VERSION "${WEBHTV_MDK_SDK_FOUND_VERSION}.${VALUE}")
  endif()
endforeach()
if(NOT WEBHTV_MDK_SDK_FOUND_VERSION STREQUAL WEBHTV_MDK_SDK_VERSION)
  message(FATAL_ERROR "The prepared MDK SDK reports version ${WEBHTV_MDK_SDK_FOUND_VERSION} but ${WEBHTV_MDK_SDK_LOCK_FILE} pins ${WEBHTV_MDK_SDK_VERSION}")
endif()

# Hand the prepared cache to fvp as its documented pin inputs. fvp resolves the
# archive as <FVP_DEPS_URL>/<platform archive name>, re-verifies FVP_DEPS_SHA256
# itself, and keeps its own extraction/deployment rules unchanged.
file(TO_CMAKE_PATH "${WEBHTV_MDK_SDK_CACHE_DIR}" WEBHTV_MDK_SDK_CACHE_POSIX)
if(WEBHTV_MDK_SDK_CACHE_POSIX MATCHES "^/")
  set(WEBHTV_MDK_SDK_DEPS_URL "file://${WEBHTV_MDK_SDK_CACHE_POSIX}")
else()
  set(WEBHTV_MDK_SDK_DEPS_URL "file:///${WEBHTV_MDK_SDK_CACHE_POSIX}")
endif()

if(DEFINED FVP_DEPS_URL AND NOT "${FVP_DEPS_URL}" STREQUAL "${WEBHTV_MDK_SDK_DEPS_URL}")
  message(FATAL_ERROR "FVP_DEPS_URL is already set to '${FVP_DEPS_URL}', which bypasses the MDK SDK pin. Remove -DFVP_DEPS_URL or change scripts/mdk-sdk.lock.json.")
endif()
if(DEFINED FVP_DEPS_SHA256 AND NOT "${FVP_DEPS_SHA256}" STREQUAL "${WEBHTV_MDK_SDK_ARCHIVE_SHA256}")
  message(FATAL_ERROR "FVP_DEPS_SHA256 is already set to '${FVP_DEPS_SHA256}', which bypasses the MDK SDK pin. Remove -DFVP_DEPS_SHA256 or change scripts/mdk-sdk.lock.json.")
endif()
set(FVP_DEPS_URL "${WEBHTV_MDK_SDK_DEPS_URL}" CACHE STRING
  "Base URL of the pinned MDK SDK archives (set by apps/desktop-flutter/windows/mdk_sdk_config.cmake)" FORCE)
set(FVP_DEPS_SHA256 "${WEBHTV_MDK_SDK_ARCHIVE_SHA256}" CACHE STRING
  "Expected SHA-256 of the pinned MDK SDK archive (set by apps/desktop-flutter/windows/mdk_sdk_config.cmake)" FORCE)

set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${WEBHTV_MDK_SDK_LOCK_FILE}"
  "${WEBHTV_MDK_SDK_PREPARE_SCRIPT}"
  "${WEBHTV_MDK_SDK_ARCHIVE}")

message(STATUS "MDK SDK ${WEBHTV_MDK_SDK_VERSION} (${WEBHTV_MDK_SDK_PLATFORM}) pinned: ${WEBHTV_MDK_SDK_DEPS_URL}/${WEBHTV_MDK_SDK_ARCHIVE_NAME}")
message(STATUS "MDK SDK archive sha256: ${WEBHTV_MDK_SDK_ARCHIVE_SHA256}")
