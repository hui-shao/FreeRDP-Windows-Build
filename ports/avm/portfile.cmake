vcpkg_check_linkage(ONLY_STATIC_LIBRARY)
vcpkg_from_github(
    OUT_SOURCE_PATH SOURCE_PATH
    REPO AOMediaCodec/avm
    REF 966a7d7cd6fcf60360caf5dc413b2aeeb65e144d
    SHA512 e3973307c6d72bd6c4e3c3f5a5f2d73b12313a2770fa3abf9c15d978483dd45434d937aa43a6605d12a27bceab75f8be82d3285275c07b32c54003f309c1938c
)
vcpkg_find_acquire_program(NASM)
vcpkg_find_acquire_program(PERL)
vcpkg_cmake_configure(
    SOURCE_PATH "${SOURCE_PATH}"
    OPTIONS
        -DENABLE_APPS=OFF
        -DENABLE_DOCS=OFF
        -DENABLE_EXAMPLES=OFF
        -DENABLE_TESTDATA=OFF
        -DENABLE_TESTS=OFF
        -DENABLE_TOOLS=OFF
        # Use the upstream CI profile without optional TensorFlow Lite encoder heuristics.
        -DCONFIG_ML_PART_SPLIT=0
        -DCONFIG_DIP_EXT_PRUNING=0
        "-DCMAKE_ASM_NASM_COMPILER=${NASM}"
        "-DPERL_EXECUTABLE=${PERL}"
)
vcpkg_cmake_install()
vcpkg_fixup_pkgconfig()
vcpkg_install_copyright(FILE_LIST "${SOURCE_PATH}/LICENSE" "${SOURCE_PATH}/PATENTS")
