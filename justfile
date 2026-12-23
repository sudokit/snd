default: run

run: build
    ./src.bin

run_rel: build_release
    ./rel

build spall="false":
    odin build src -debug -linker:mold -microarch:native {{ if spall == "true" { "-define:SPALL=true" } else { "" } }}

build_release:
    odin build src -debug -linker:mold -microarch:native -o:speed -out:rel

check_error:
    -@odin check src
