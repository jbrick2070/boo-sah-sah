# Placement comparison evidence

These compressed CSV files are the complete ordered output of
`../dump_placements.cpp`, run on the M6 with Apple clang `-O2
-ffp-contract=off` and on the wired Windows PC with MSVC `/O2 /fp:precise`.
They contain 777 Shenzhen and 4,207 Taipei placements. The helper used the
original `city_modules.cpp` and `bmesh.cpp` from each checkout; the files and
`city_modules.hpp` had identical SHA-256 on both machines. Both original BMESH
assets also had identical SHA-256: Shenzhen
`6fb8a8998ebb3dece0ab0282e723070dc482d1d6aeb77652849bded8efcb01ab` and Taipei
`ddbb4fcf5c62aa8fad845679fd4088e03b5c7233aa8c9fc8517476563c70ac01`.

The comparison reports 4,984 ordered placements with identical kit, part,
seed, module indices and chunk coordinates. The largest absolute difference
across 16 float fields was 0.00000334, below the check's 0.0001 tolerance.
These records cover the layout, not selected LODs, rendered pixels or runtime
performance. The Windows helper and outputs were made in an isolated regression
scratch directory; the Windows source checkout was not changed.

SHA-256 of the uncompressed output:

- Mac: `b3590ad276f38f3971368522c791d237ff3fbd45d80c1f30b6079ba88d4c027b`
- Windows: `bb20d940324d34d4040f65f7a066ea946ebded34c30fee972415a85c2cdc6d99`
