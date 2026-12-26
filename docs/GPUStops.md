# When macOS stops the GPU

Now and then macOS stops the GPU in the middle of a picture. Most likely the Mac's GPU has then got into a bad state that lasts until the Mac is restarted, whatever the
picture and however long its work takes. That is not proven yet, see [Still to be shown](#still-to-be-shown). If it happens more than once, restart the Mac before
looking for a fault in a shader.

## How it shows

A picture fails with "macOS stopped the GPU: its work took too long." (`MTL4CommandQueueError.timeout`). The system log says which kind it was:

```bash
/usr/bin/log show --last 1h --style compact --predicate 'process == "kernel" AND (eventMessage CONTAINS "GPURestart" OR eventMessage CONTAINS "Channel error")'
```

| Log | What it means | What is lost |
|---|---|---|
| `GPURestartSignaled … type=1` | "CDM Kill timeout": compute work did not let go when it was told to | What every app was drawing |
| `GPURestartSignaled … type=2` | "progress timeout": nothing came out of the GPU for too long | What every app was drawing |
| `AGX: Channel error 14` | "Impacting Interactivity" | Only our own work |

macOS counts the first two since the Mac was started; more than 0 means that it has happened:

```bash
ioreg -r -d 1 -c IOAccelerator | grep -o '"recoveryCount"=[0-9]*'
```

## What was found

On an M4 Max with macOS 27.3.1, 25 and 26 December 2026. No stop was provoked for it, since that would disturb every app on the Mac. So it is not a count for each way of drawing,
but what the log, timings and a system trace say.

| Question | Answer |
|---|---|
| Since when? | The Mac had run for four days without one. The first came at 22:00 on 25 December, a "progress timeout" while twelve test processes used the GPU at once. By 04:16 there had been 14 resets and three of the mild kind |
| How often? | About once in 16,000 path-traced samples, once in 7 minutes of rendering. Before 22:00 some 147,000 samples had gone through without one, where about ten would be expected |
| Is it the path tracer? | Not only. One of the first stops hit the solver for smoke, another came while none of this work was running |
| Does a sample take too long? | None was seen that does. In 1,218 samples of a campfire, 16,758 pieces of 0.5 to 2.4 ms, none took over 1.4 ms more than usual. The limit is likely 40 ms, as [Asahi Linux's driver](https://raw.githubusercontent.com/AsahiLinux/linux/asahi/drivers/gpu/drm/asahi/initdata.rs) sets it. But no stop came in that run, so a rare long one is not ruled out |
| Does a ray get lost or a loop never end? | No. With every random number at its lowest and at its highest there is no ray without a direction. A picture that was stopped goes through at the next try, with the same rays |
| Does the screen have to wait for us? | No. The window server waited 1.4 ms at most without our work and 0.9 ms with it (3 s each, screen locked) |
| Did it happen before? | Twice, in another project on the same Mac: 88 resets, and 7. Both times it was gone after a restart. The second time the same code had failed three times out of three before it, and passed five times out of five after it |

What sets it off is unknown. That it began while many processes used the GPU at once may be chance.

## Cutting a sample in pieces

A path-traced sample is worked out in pieces of a few milliseconds (`SceneGPU.pieces(of:)`), with the same picture to the bit and as fast. Other work on the GPU gets its turn
between them. How long other compute work waits while samples of 13.4 ms run one after another, for a picture 3840 wide:

| Way | Half of the time | 99 in 100 | At most |
|---|---|---|---|
| A sample in one go | 0.27 ms | 11.5 ms | 13.1 ms |
| Four dispatches in one encoder | 0.32 ms | 10.0 ms | 12.8 ms |
| The same without barriers | 0.32 ms | 9.8 ms | 11.2 ms |
| **An encoder for each piece, as it is** | 0.29 ms | 3.4 ms | 4.6 ms |
| A command buffer for each | 0.28 ms | 2.8 ms | 5.0 ms |
| A commit for each | 0.29 ms | 2.9 ms | 5.0 ms |

It did not make the stops rarer: five or six in 40 minutes of rendering before, four in 26 minutes after. But three of those four were of the mild kind, and none of ten before.

## Core Image may keep quiet

Core Image works on the GPU, too. When that work is lost, some of its calls say nothing, and what they give is empty or half done:

| Call | When its work is lost |
|---|---|
| `startTask(toRender:from:to:at:)` and `waitUntilCompleted()` | Throws |
| `writePNGRepresentation`, `writeOpenEXRRepresentation` | Throws "The operation couldn't be completed. (CINonLocalizedDescriptionKey error 3.)" |
| `pngRepresentation` | Returns nil |
| `render(_:toBitmap:…)`, `createCGImage` | **Nothing** |

Found by telling a test process that its command buffers were lost, while the GPU did its work as always (macOS 27.3).

- `startTask` with a `CIRenderDestination` for the memory takes the place of `render(_:toBitmap:…)`. It gives the same bytes once the destination has the same `colorSpace`.
- A context with `.useSoftwareRenderer` is no way out: it sends as much work to the GPU as one without. ImageIO sends none.
- Tries need a pause between them. A stop lasts 6 to 10 ms and a short copy half a millisecond, so all of them could fall into one stop.

## What the library does

A renderer whose work was stopped draws nothing any more. `SceneGPU.stopReason` says why, `onStop` is called once, and `finish()` throws. An app takes another `SceneGPU` and begins
the picture again: the Renderer does so in its viewport and, up to twice for each picture, in its renders. A picture whose samples are all there is not drawn again when only its
file could not be written: the Renderer writes it again.

The air of an effect depends on every step before it, so a lost one spoils all that follow. `EffectTrack` takes another `AirSolver` then and goes on from the last air that it
knows to be whole, a second of the timeline before at most while that is in memory. Pictures and airs that were lost leave the memory, and none gets to the disk. It makes the
pictures again as it comes by, and `lost` has those where it does not. When it is stopped three times without getting any further, it throws and says what may help. An app that puts
a picture into a file asks `AirVolume.finish()` first, which throws when the picture was lost: `go(to:)` then gives it once more.

Waiting for a `MTLSharedEvent` is not enough to know that work was done. Where a queue signals one after a piece of work that was lost, it gets its number all the same (macOS 27.3),
and what is in the memory looks like a result. Only the feedback of `commit(_:options:)` tells. `AirWork` keeps both together.

Reading a height map or a sky, and making the smaller sizes of any picture, is done again up to twice, 50 ms later each time (`Pictures.swift`). After three tries it throws "The GPU
could not read this picture in 3 tries." `ImageDifference.make`, which compares two pictures, uses `createCGImage` and does not notice a stop.

`AGX_RELAX_CDM_CTXSTORE_TIMEOUT=1` in the environment is said to let work hold on to the GPU for longer ([MLX](https://github.com/ml-explore/mlx/issues/3267)). It is for finding
faults, never for an app: the whole Mac waits as long.

## Still to be shown

Restart the Mac and render 63,000 samples, about 25 minutes of the campfire film. If the explanation is right there is no stop; if it is wrong there are about four.
