define_property(TARGET PROPERTY ATTACHED_ASSETS
    BRIEF_DOCS "Attached assets folder to the target"
    FULL_DOCS "Attached assets folder to the target")

# Detects build host CPU support for all AVX-512 subsets used by the project
# (avx512f, avx512vl, avx512dq). Only when all three are present the AVX-512
# compiler flags are enabled; otherwise the AVX2 baseline is kept.
# The result is cached in MK_CPU_SUPPORTS_AVX512 and can be overridden explicitly
# via -DMK_CPU_SUPPORTS_AVX512=ON/OFF.
# On Linux (including wine-msvc cross-compilation, where the build host is Linux)
# /proc/cpuinfo is used. Other native hosts fall back to a CPUID probe compiled
# and run with the host compiler.
function(mk_detect_avx512_support outVar)
    if (NOT DEFINED MK_CPU_SUPPORTS_AVX512)
        set(_avx512_supported OFF)

        if (CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux" AND EXISTS "/proc/cpuinfo")
            file(STRINGS "/proc/cpuinfo" _cpu_flags_lines REGEX "^flags[ \t]*:")
            if (_cpu_flags_lines)
                list(GET _cpu_flags_lines 0 _cpu_flags_line)
                set(_has_all_avx512_subsets ON)
                foreach(_feature avx512f avx512vl avx512dq)
                    if (NOT _cpu_flags_line MATCHES "(^|[ \t])${_feature}([ \t]|$)")
                        set(_has_all_avx512_subsets OFF)
                    endif()
                endforeach()
                set(_avx512_supported ${_has_all_avx512_subsets})
            endif()
        elseif (NOT CMAKE_CROSSCOMPILING)
            include(CheckCXXSourceRuns)
            check_cxx_source_runs([[
#include <stdint.h>
#if defined(_MSC_VER)
#include <intrin.h>
static int has_all_avx512_subsets(void)
{
    int info[4];
    __cpuid(info, 0);
    if (info[0] < 7) {
        return 0;
    }
    __cpuid(info, 1);
    if ((info[2] & (1 << 27)) == 0) {
        return 0;
    }
    unsigned long long xcr0 = _xgetbv(0);
    if ((xcr0 & 0xE6ULL) != 0xE6ULL) {
        return 0;
    }
    __cpuidex(info, 7, 0);
    const unsigned int mask = (1u << 16) | (1u << 17) | (1u << 31);
    return (static_cast<unsigned int>(info[1]) & mask) == mask;
}
#elif defined(__i386__) || defined(__x86_64__)
#include <cpuid.h>
static int has_all_avx512_subsets(void)
{
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    if (__get_cpuid_max(0, 0) < 7) {
        return 0;
    }
    __cpuid(1, eax, ebx, ecx, edx);
    if ((ecx & (1u << 27)) == 0) {
        return 0;
    }
    unsigned int xcr0_lo = 0, xcr0_hi = 0;
    __asm__ volatile ("xgetbv" : "=a"(xcr0_lo), "=d"(xcr0_hi) : "c"(0));
    unsigned long long xcr0 = (static_cast<unsigned long long>(xcr0_hi) << 32) | xcr0_lo;
    if ((xcr0 & 0xE6ULL) != 0xE6ULL) {
        return 0;
    }
    __cpuid_count(7, 0, eax, ebx, ecx, edx);
    const unsigned int mask = (1u << 16) | (1u << 17) | (1u << 31);
    return (ebx & mask) == mask;
}
#else
static int has_all_avx512_subsets(void)
{
    return 0;
}
#endif
int main(void)
{
    return has_all_avx512_subsets() ? 0 : 1;
}
]] MK_CPU_AVX512_PROBE_SUPPORTED)
            if (MK_CPU_AVX512_PROBE_SUPPORTED)
                set(_avx512_supported ON)
            endif()
        endif()

        set(MK_CPU_SUPPORTS_AVX512 ${_avx512_supported} CACHE BOOL
            "Build host CPU supports AVX-512 (avx512f, avx512vl, avx512dq); override to force AVX-512 flags" FORCE)
    endif()

    set(${outVar} "${MK_CPU_SUPPORTS_AVX512}" PARENT_SCOPE)
endfunction()

mk_detect_avx512_support(MK_CPU_SUPPORTS_AVX512)
message(STATUS "MK: build host CPU supports AVX-512 (avx512f+avx512vl+avx512dq): ${MK_CPU_SUPPORTS_AVX512}")

function(set_common_flags inTargetName)
    if (MSVC)
        if (MK_CPU_SUPPORTS_AVX512)
            set(_mk_arch_flag /arch:AVX512)
        else()
            set(_mk_arch_flag /arch:AVX2)
        endif()

        target_compile_options(${inTargetName} PRIVATE
          -W4 -WX -MD ${_mk_arch_flag}
        )

        target_compile_definitions(${inTargetName} PRIVATE
            _CRT_SECURE_NO_WARNINGS _ITERATOR_DEBUG_LEVEL=0
        )
    else()
        set(_mk_avx512_flags "")
        if (MK_CPU_SUPPORTS_AVX512)
            set(_mk_avx512_flags -mavx512f -mavx512vl -mavx512dq)
        endif()

        target_compile_options(${inTargetName} PRIVATE
            -Wall -Werror -Wunused-variable -static-libstdc++ -mavx2 -msse3 -msse -mavx
            ${_mk_avx512_flags}
        )
    endif()

    if (ENABLE_PROFILER)
        debug_message("Enable Profiler for ${inTargetName}")

        target_compile_definitions(${inTargetName} PRIVATE
            ENABLE_PROFILER
        )
    endif()
endfunction()


function(add_grpc_generated_sources inTargetName inProtoSourcesList)
    if (NOT EXISTS "${_PROTOBUF_PROTOC}")
        find_program(_PROTOBUF_PROTOC protoc
            REQUIRED
            PATHS "${THIRDPARTY_DIR}/${HOST_PREFIX}"
            PATH_SUFFIXES "bin"
            NO_DEFAULT_PATH
        )
        message(STATUS "protoc used is ${_PROTOBUF_PROTOC}")
    endif()

    if (NOT EXISTS "${_GRPC_CPP_PLUGIN_EXECUTABLE}")
        find_program(_GRPC_CPP_PLUGIN_EXECUTABLE grpc_cpp_plugin
            REQUIRED
            PATHS "${THIRDPARTY_DIR}/${HOST_PREFIX}"
            PATH_SUFFIXES "bin"
        )
        message(STATUS "grpc C++ plugin used is ${_GRPC_CPP_PLUGIN_EXECUTABLE}")
    endif()

    set(_grpc_generated_sources "")
    foreach(_proto_source ${inProtoSourcesList})
        get_filename_component(_proto_source_absolute "${_proto_source}" ABSOLUTE)
        get_filename_component(_proto_source_path "${_proto_source_absolute}" PATH)
        get_filename_component(_proto_source_name "${_proto_source}" NAME_WE)

        set(_grpc_generated_source_cc      "${CMAKE_CURRENT_BINARY_DIR}/${_proto_source_name}.pb.cc")
        set(_grpc_generated_source_h       "${CMAKE_CURRENT_BINARY_DIR}/${_proto_source_name}.pb.h")
        set(_grpc_generated_source_grpc_cc "${CMAKE_CURRENT_BINARY_DIR}/${_proto_source_name}.grpc.pb.cc")
        set(_grpc_generated_source_grpc_h  "${CMAKE_CURRENT_BINARY_DIR}/${_proto_source_name}.grpc.pb.h")

        list(APPEND _grpc_generated_sources
            ${_grpc_generated_source_cc}
            ${_grpc_generated_source_h}
            ${_grpc_generated_source_grpc_cc}
            ${_grpc_generated_source_grpc_h})

        add_custom_command(
            OUTPUT "${_grpc_generated_source_cc}" "${_grpc_generated_source_h}" "${_grpc_generated_source_grpc_cc}" "${_grpc_generated_source_grpc_h}"
            COMMAND ${_PROTOBUF_PROTOC}
            ARGS --grpc_out "${CMAKE_CURRENT_BINARY_DIR}"
                 --cpp_out "${CMAKE_CURRENT_BINARY_DIR}"
                 -I "${_proto_source_path}"
                 --plugin=protoc-gen-grpc="${_GRPC_CPP_PLUGIN_EXECUTABLE}"
                 "${_proto_source_absolute}"
            DEPENDS "${_proto_source_absolute}"
        )

        if (NOT TARGET GenerateProtos)
            add_custom_target(GenerateProtos ALL DEPENDS "${_grpc_generated_source_cc}")
        endif()
    endforeach()

    add_library(${inTargetName}-grpc STATIC ${_grpc_generated_sources})

    if (MSVC)
        target_compile_definitions(${inTargetName}-grpc PRIVATE
            _CRT_SECURE_NO_WARNINGS _ITERATOR_DEBUG_LEVEL=0
        )

        target_compile_options(${inTargetName}-grpc PRIVATE
            -MD
        )
    endif()

    target_include_directories(${inTargetName}-grpc PUBLIC ${CMAKE_CURRENT_BINARY_DIR})
    target_link_libraries(${inTargetName}-grpc PUBLIC gRPC::grpc++)

    target_link_libraries(${inTargetName} PRIVATE ${inTargetName}-grpc)

    add_dependencies(${inTargetName}-grpc GenerateProtos)
endfunction()


macro(debug_message inMessage)
    if (${VERBOSE})
        message(STATUS "* ${inMessage}")
    endif()
endmacro()


function(copy_crosscompile_artifacts inTargetName inDestPath)
    # Check if we are in a crosscompile mode
    if (${CMAKE_CROSSCOMPILING})
        set(_filesToCopy "")
        get_target_property(_linkedLibs ${inTargetName} LINK_LIBRARIES)
        if (_linkedLibs)
            debug_message("${inTargetName} LINK_LIBRARIES = ${_linkedLibs}")

            foreach(_lib ${_linkedLibs})
                get_target_property(_libType ${_lib} TYPE)
                if (NOT ${_libType} STREQUAL "SHARED_LIBRARY")
                    debug_message("skipping non-shared ${_lib}")
                    continue()
                endif()

                get_target_property(_isImported ${_lib} IMPORTED)

                if (_isImported)
                    get_target_property(_location ${_lib} IMPORTED_LOCATION)
                else()
                    get_target_property(_location ${_lib} LOCATION)
                endif()

                debug_message("${_lib} LOCATION = ${_location}")
                list(APPEND _filesToCopy "${_location}")
            endforeach()
        endif()

        debug_message("${inTargetName} FILES_TO_COPY = ${_filesToCopy}\n    TO ${inDestPath}")
        add_custom_command(TARGET ${inTargetName} POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:${inTargetName}> ${inDestPath})
        foreach(_filePath ${_filesToCopy})
            add_custom_command(TARGET ${inTargetName} POST_BUILD
                COMMAND ${CMAKE_COMMAND} -E copy ${_filePath} ${inDestPath})
        endforeach()

        if (MSVC)
            add_custom_command(TARGET ${inTargetName} POST_BUILD
                COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_PDB_FILE:${inTargetName}> ${inDestPath})
        endif()

        get_target_property(_attachedAssets ${inTargetName} ATTACHED_ASSETS)
        debug_message("${inTargetName} ATTACHED_ASSETS = ${ATTACHED_ASSETS}")
        if (_attachedAssets)
            add_custom_command(TARGET ${inTargetName} POST_BUILD
                COMMAND ${CMAKE_COMMAND} -E copy_directory
                ${_attachedAssets} ${inDestPath}/assets)
        endif()
    endif()
endfunction()


# Configures .vimrc and compiles_commands.json to correctly relfect compiling includes
# for the VIM YCM and ALE plugins to work properly.
# Specifies ALE build folder and YCM compile commands folder, uses compdb to add headers
# compile command to the compile_commands.json, patches resulting compile_commands.json
# using special Python 3 script to enable ALE and YCM to recognize special case include
# folders.
# @param inTargetName
#   specify a target to create a dependency on patching scripts.
function(set_vim_ycm_settings inTargetName)
    set(_vimrc_content "")

    if (EXISTS "${CMAKE_SOURCE_DIR}/../.vimrc")
        file(READ "${CMAKE_SOURCE_DIR}/../.vimrc" _vimrc_content)
        debug_message(".vimrc=${_vimrc_content}")

        string(REGEX MATCH
            "([ \t\n]*let g[:]ale_c_build_dir_names[ ]*[=][ ]*[[].*[]][ \t]*[\n]*)"
            _tmp
            "${_vimrc_content}"
        )
        debug_message("_tmp=${_tmp}")

        string(REPLACE "${_tmp}" "" _vimrc_content "${_vimrc_content}")
        debug_message("_vimrc_content=${_vimrc_content}")

        string(REGEX MATCH
            "([ \t\n]*let g[:]ycm_clangd_args=[[].*[]][ \t]*[\n]*)"
            _tmp
            "${_vimrc_content}"
        )

        string(REPLACE "${_tmp}" "" _vimrc_content "${_vimrc_content}")
    endif()

    set(_vimrc_extra_content "
let g:ale_c_build_dir_names = ['${CMAKE_BINARY_DIR}']
let g:ycm_clangd_args = ['--compile-commands-dir=${CMAKE_SOURCE_DIR}']")

    file(WRITE "${CMAKE_SOURCE_DIR}/../.vimrc" "${_vimrc_content} ${_vimrc_extra_content}")

    set(_clangd_config_content "
CompileFlags:
  CompilationDatabase: ${CMAKE_SOURCE_DIR}")

    file(WRITE "${CMAKE_SOURCE_DIR}/../.clangd" "${_clangd_config_content}")

    add_custom_command(
        OUTPUT ${CMAKE_BINARY_DIR}/compile_commands_fixed.json
        COMMAND python3 ${MK_UTILS_DIR}/fix-compile-commands.py ${CMAKE_BINARY_DIR}
        DEPENDS ${CMAKE_BINARY_DIR}/compile_commands.json
    )
    # Add a target to make sure the custom command runs
    add_custom_target(FixCompileCommands ALL
        DEPENDS ${CMAKE_BINARY_DIR}/compile_commands_fixed.json
    )

    add_dependencies(FixCompileCommands UpdateCompileCommands)

    # https://stackoverflow.com/questions/78443870/cmake-automaticaly-update-compilation-database-with-compdb
    add_custom_command(
        OUTPUT ${CMAKE_SOURCE_DIR}/compile_commands.json
        COMMAND compdb -p ${CMAKE_BINARY_DIR} list > ${CMAKE_SOURCE_DIR}/compile_commands.json
        DEPENDS ${CMAKE_BINARY_DIR}/compile_commands_fixed.json
    )

    add_custom_target(UpdateCompileCommands ALL
        DEPENDS ${CMAKE_SOURCE_DIR}/compile_commands.json)

    if (TARGET GenerateProtos)
        add_dependencies(FixCompileCommands GenerateProtos)
    endif()

    add_dependencies(${inTargetName} FixCompileCommands)
endfunction()


function(add_doxygen_generation inConfigFile)
  configure_file(${inConfigFile} ${CMAKE_BINARY_DIR}/Doxyfile @ONLY)

  add_custom_target(DoxygenDocs ALL
    COMMAND doxygen Doxyfile
    WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
    DEPENDS ${CMAKE_BINARY_DIR}/Doxyfile
  )
endfunction()


function(add_poxy_generation inConfigFile)
  configure_file(${inConfigFile} ${CMAKE_BINARY_DIR}/poxy.toml @ONLY)

  if (VERBOSE)
    set(_poxy_verbose_flag "-v ")
  else()
    set(_poxy_verbose_flag "")
  endif()

  add_custom_target(PoxyDocs ALL
    COMMAND poxy ${_poxy_verbose_flag}--html --no-xml poxy.toml
    WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
    DEPENDS ${CMAKE_BINARY_DIR}/poxy.toml
  )
endfunction()


# Adds a CTest target for the given source of the given target.
# @param inTarget
#   a target which source needs to be tested; can be executable, in this case this
#   function will expect ${inTarget}_SOURCES to contain all needed executable sources
#   for compiling tests.
# @param inSourceToTest
#   a path to the source relative to the CMAKE_CURRENT_SOURCE_DIR folder;
#   this function expects that this path contains ${inSourceToTest}_tests.cpp file
#   with C++ main and testing code.
function(add_target_test inTarget inSourceToTest)
    string(REPLACE "/" "-" _execName ${inSourceToTest})

    get_target_property(_targetType ${inTarget} TYPE)
    if (_targetType STREQUAL "EXECUTABLE")
        add_executable(${_execName}_tests
            ${${inTarget}_SOURCES}
            "${CMAKE_CURRENT_SOURCE_DIR}/${inSourceToTest}_tests.cpp"
        )

        get_target_property(_libs ${inTarget} LINK_LIBRARIES)
        target_link_libraries(${_execName}_tests PRIVATE ${_libs})
    else()
        add_executable(${_execName}_tests
            "${CMAKE_CURRENT_SOURCE_DIR}/${inSourceToTest}_tests.cpp"
        )

        target_link_libraries(${_execName}_tests PRIVATE ${inTarget})
    endif()

    target_include_directories(${_execName}_tests
        PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}
    )

    set_common_flags(${_execName}_tests)

    if (LINUX)
      add_test(NAME ${_execName}-tests
         COMMAND valgrind
             --leak-check=full
             --show-leak-kinds=all
             --track-origins=yes
             --error-exitcode=1
             $<TARGET_FILE:${_execName}_tests>
      )
    else()
      add_test(NAME ${_execName}-tests
        COMMAND $<TARGET_FILE:${_execName}_tests>
      )
    endif()
endfunction()

