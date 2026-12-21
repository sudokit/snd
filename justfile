default: run

run: build
    ./src.bin

run_rel: build_release
    ./rel

build:
    odin build src -debug -linker:mold -microarch:native

build_release:
    odin build src -debug -linker:mold -microarch:native -o:speed -out:rel

check_error:
    -@odin check src
