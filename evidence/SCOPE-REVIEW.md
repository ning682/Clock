# Scope / implementation review

## Clock vs CoverSheet
`FTClockRender.mm` builds the uniform state with `clock = strcmp(h.hostName, "Clock") == 0`. The `if (clock)` block loads the shared glyph-mask texture, derives bezel scaling and returns that mask immediately. The later `CoverSheet` branch alone consults `copyCoverSheetState`. Thus that optional callback is not a dependency of the clock render path; it is intentionally unbound in the independent clock package. The recovered non-clock branches remain as reference source, but registration only exports Default and original Clock index 16.

## Font and Metal assets
Font is decompressed original data, not a compiled plugin library. Build places it next to the frontend dylib as required by `dladdr` resource lookup. Exact Metal text is supplied both as `.metal` and embedded `.inc`; runtime compiles the embedded source. `shader-manifest.json` records the original backend slices and offsets.

## Known validation boundary
Private QuartzCore ABI layouts, resolver pattern matches, ptrauth edge forwarding and device runtime behavior are not proven by syntax checking. The code retains recovered layouts and fails activation when required resolver symbols are absent. Do not replace these paths with a fake successful placeholder. A linked/signed build and device comparison are still required. Source presence is not a claim of behavioral equivalence.

## Adaptations
Independent preference domain and Darwin/filter namespace; independent IPC filenames; clock-only registration, settings and package; settings slider rewritten to expose the same five numeric values; no restart button, automatic respring or non-clock feature installer. Original recovered comments/addresses identify source provenance, not source code obtained from the original author.
