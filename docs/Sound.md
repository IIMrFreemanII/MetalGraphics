# The sound of machines, fire and water

`MetalGraphicsSound` works out what a machine sounds like from what its solver does: no recordings, no loops. An engine sounds
as its gas goes through its valves and pipes, gears as their teeth pass a load on, a tyre as it rolls and slides. It depends only on
`MetalGraphicsMachines`, runs on the CPU, and is compiled with `-O` in debug builds too. The Renderer hears its scenes with it
(`docs/Renderer.md` ▸ Machines there); why it is as it is: `docs/CarSoundPlan.md` there.
A fire roars by the heat it gives, tick by tick, and the wood in it crackles (`FireTrack`).
Water sounds by the air that it catches, which rings as bubbles, and by the drops that hit (`WaterVoice`).

```swift
let run = try MachineRun(model) { tick, controls in … }
guard let track = SoundTrack(run) else { return }        // nil: nothing of it sounds
_ = run.reading(at: 1200)
track.work(to: 1199)

// Ten seconds as a microphone 7.5 m beside it hears them, in Pa.
let ear = SoundListener([7.5, 1.2, 0])
var heard = [[Float](repeating: 0, count: 480_000)]
SoundScene.add(SoundPlayer(track, ground: 0), from: 0, to: 1200, listener: (ear, ear), into: &heard)
print(SoundMeasure(heard[0]).weighted, "dB(A)")

var level = SoundLevel()
level.play(&heard)                                       // Pa become samples for loudspeakers
try SoundFile.write(heard, to: url)
```

## How it is built

| Type | What it does |
|---|---|
| `MachineRun.listen(for:)`, `told(from:)`, `MachineTold`, `MachineSign` | In `MetalGraphicsMachines`: the solver writes down what sound needs in rows between two ticks, about 4,000 a second. What it works out stays the same to the last bit, listened to or not |
| `MachineVoice` | In a `MachineModel`: pipes, housings, places. A recipe says it with `Exhaust`, `Inlet`, `GearCase` and `FrameTubes` (`docs/Machines.md` ▸ What it sounds like); the rest is taken from the machine |
| `SoundTape` | What the three below have in common, and what a `SoundPlayer` plays: samples by time, and up to where they are known |
| `SoundTrack` | A machine's sound along the time line: 48,000 samples for each second of the machine's own time, source by source, in Pa at 1 m |
| `FireTrack` | A fire's, from the kilowatts of its ticks: `add(_:from:)`, with what `AirSolver.takeBurnt()` gives, and `add(_:pops:from:)` with the pops of the wood. Any moment can be made on its own, so nothing is kept but the heats |
| `WaterVoice` | Water's, from the `WaterNoise` of its ticks: the air it caught and the drops that hit, `add(_:from:)`. Any moment can be made on its own. It keeps the numbers of its ticks and their bubbles and drops, at most some 200 KB a second |
| `SoundScene`, `SoundPlayer`, `SoundListener` | What reaches a listener of it: later, quieter and with the pitch that motion gives, straight and by way of the ground, at one microphone or two ears |
| `SoundStream` | The same piece by piece for loudspeakers. It follows a clock, and blends where the sound goes on in another way |
| `SoundLevel` | Pa become samples: slowly to an even loudness, from 25 to 110 dB, then a limiter. What falls below 80 dB is followed much more slowly, so that what an engine leaves behind is not lifted up |
| `SoundOutput` | Gives samples to the loudspeakers through a ring in which neither thread waits; `silent` for tests |
| `SoundFile`, `MovieFile` | WAV files, and MP4 films of pictures with sound |
| `SoundMeasure` | dB, dB(A), octaves, notes, level over time |
| `SoundSpectrum` | Forty columns a second for `SpectrumView` (`docs/MediaViews.md`) |
| `SoundGroup`, `SoundMix` | In `MetalGraphicsMachines`: the ten kinds of sound, and a mixer over them. `RenderScene.mix` saves one with a scene |

- **A tick always has the same samples**, played to, jumped to or rendered. A change of a control makes again only what follows it.
- **Slow motion** is a tape that runs slower: at a tenth of the speed all is ten times deeper, and the way through the air takes ten times as long.
- **Memory:** 16-bit floats, 100 MB for a track (`room:`). What was not used for the longest time is given up and made again from what the voice
  remembered, kept every 30 ticks. A silent source takes none.
- **Threads:** a track has a lock and may be worked on by one thread and listened to by another. `work(to:until:)` stops at a time.
- `SoundTrack.notes(at:)` gives the notes that the speeds make: turns, firing, teeth. `rests` says where each source is, to tell which part it belongs to.

## What sounds, and where the numbers come from

*Chosen* means set by ear or by a rough size, not worked out. Everything else follows from the machine's own numbers.

| Source | Worked out | Chosen |
|---|---|---|
| Exhaust | Gas through the valves from the cylinder's own pressure and heat; waves both ways in every pipe, with fronts that get steeper; what the open end gives off and sends back; a silencer as a can around a pierced pipe | How much its wool takes, how much is lost where pipes meet, the hiss of the jet |
| Bangs | The unburnt part of what the cylinders let out, which burns where the headers meet, at 44 MJ for a kg | When it catches (in the solver) |
| Intake | The same waves in runners, chamber and mouth; a throttle that lets little through when shut | The hiss at the plate |
| Engine block | The pressure in the cylinders, and what shakes the block | Its sixteen notes and how long they ring |
| Gears | How much the stiffness of the teeth in contact changes, from how they are cut, and the load; dogs, cones and clutches with their real forces | How much is left after the tips are ground back; how softly plates hiss |
| Tyres rolling | The EU's table for cars by octave and speed (2015/996, table F-1) | The load on a tyre of that table's cars |
| Tyres sliding | Three blocks of tread on a road that holds better the slower they slide | Their mass and springs |
| Brakes | A part of the power they take | That part |
| Wind | The sixth power of the speed; the note of `FrameTubes` | dB for a square metre of drag |
| Frame and what it hits | The forces of the solver | What a N gives, and that loose things ring like wood |
| Fire | The gas that swells as heat is given off, (γ−1)/(4πc²r)·dQ/dt, up to about 25 Hz; how strong the noise above that is, from how the heat flutters at 15 Hz | The noise itself, whose power falls with f^−5/2 up to 11 kHz |
| Wood that crackles | When water boils under the char, how often and how loud: a pop at most each tick | What a pop sounds like: a note between 0.9 and 8 kHz that dies away in milliseconds, 0.25 Pa at 1 m for the middle one |
| Water | Each bubble rings at the note of its radius (Minnaert), dies away as van den Doel says and pushes the air as much as its own volume changes; how many there are of each size (Deane and Stokes), so that they hold the air; a drop by the momentum that it gives up while it runs its own width | A tenth of the pressure of the water's speed as what is out of balance when a bubble closes, the rise of its pitch, the largest bubble (a tenth of a tick's air, at most 10 mm), at most 48 bubbles and 32 drops a tick, the widths of the drops around their mean |

The roar follows [Chadwick and James](https://research.cs.cornell.edu/Sound/fire/): the simulation gives the low notes, and noise that fits on to
them the rest. The slope is theirs, for turbulent flames; [many measured flames fall steeper](https://eprints.soton.ac.uk/509852/). Puffs slower than
16 Hz, which no ear hears, are left out. A wood fire of 50 kW gives 45 dB or 24 dB(A) at 1 m, petrol with 300 kW 57 dB or 35 dB(A). With six
pops a second the wood gives 59 dB. That is with cells of 2 and 4 cm. The wood with cells of 1 cm is 1 dB(A) louder, with 4 cm 6 dB(A) quieter.

Water's formulas are Minnaert's and van den Doel's as [Cirio and others, "Vibrotactile Rendering of Splashing Fluids"](https://people.irisa.fr/Maud.Marchal/Publications/CML13.pdf),
give them. That the sound of a liquid is above all that of its bubbles is as in [Zheng and James, "Harmonic Fluids"](https://www.cs.cornell.edu/projects/HarmonicFluids/), and their
sizes are after [Deane and Stokes, 2002](https://www.nature.com/articles/nature00967). At 1.5 m/s a bubble of 1 mm gives 27 dB at its first wave at 1 m, one of 5 mm 36 dB. A tap
that takes 0.05 l of air a second with it at that speed gives 39 dB or 40 dB(A).

**Left out:** other rooms than an open field, what stands between a source and a listener, echoes of walls, how a housing shapes sound by direction,
the ear's own shape (ears differ by time and level only), and air that swallows high notes on a long way.

## Cost

For a frame of 1/60 s of the Renderer's Car, with 15 sources, about 0.6 ms to make the sound in a release build. In a debug build 1.2 ms, 0.24 ms to listen to it with two
ears, and 0.5% more for the solver to write down what is needed. All of it runs beside the frame, on threads of its own. Nothing of it runs for a machine that no one listens to.
Water is cheap too: a second of it with all the bubbles and drops that a tick can have takes about 5 ms in a debug build.
With `SoundStream.measures` it also measures each group, for a mixer that is open. A fire is cheap: 28 s of it take 10 to 25 ms.

## Tests

`MetalGraphicsSoundTests`, in a debug build about half a minute: pipes against the formulas for their notes and for what an open end sends back, a pipe that
loses nothing, gas in against gas out; firing and teeth to 0.1%; 6 dB for twice the distance; the pitch of what drives by; slow motion against a tape; a jump against
playing to it, bit for bit; four times as many steps of the solver, within 2 dB in every octave from 125 Hz to 8 kHz; rolling against the EU's table; files
read back. `FireTrackTests`: the pressure of heat that swings, noise that fits on to it, the same samples from any moment on, and pops where they were told. `WaterVoiceTests`: the note of a bubble, how it dies away, the sizes and the air they hold, a drop's momentum and the same samples however they are cut. `AfterBurnTests` (`MetalGraphicsMachinesTests`) has what the solver writes down and what burns late, `SpectrumViewTests` the picture.
