<p align="center"><img src="assets/github-social-1280x640.jpg" alt="Ptolemy" width="640"></p>

# Ptolemy

[docs/open_letter.md](docs/open_letter.md): An Open Letter on the Use of AI in the Project

Ptolemy is a PowerPC Mac emulator for Apple silicon. It runs Mac OS 9.2.2 and Mac OS X from 10.0 to Leopard
10.5 for PowerPC, unmodified (their own kernel or nanokernel, drivers, Finder and applications), in a window or full
screen on a current Mac. The PowerPC code is translated to ARM64 and runs on the Mac's CPU cores under
Hypervisor.framework; the systems' own graphics drivers drive an emulated ATI Radeon 9700, Radeon 9000 or 3dfx
Voodoo 5 5500, whose 2D and 3D work runs on the Mac's GPU through Metal.

**1.0 beta 6**, the largest release since the first beta. A hobby project, made for fun by a human and several
frontier models. Expect rough edges: most applications and games have never been tried.
[Download it](#download) · [what's new](#whats-new-in-beta-6) · [how it works](#how-it-works) · [build it](#building)

<p align="center"><img src="assets/screenshots/ptolemy-window.png" alt="Ptolemy's window with its machines" width="720"></p>

## In short

If you miss your Power Mac G4 or PowerBook G4, Ptolemy gives you one back, in a window on your Mac.

- **Your own Mac OS.** Make an image of your Mac OS 9.2.2 CD or your Mac OS X CDs or DVD, drop it onto Ptolemy's
  window, choose the disk size, and the installer runs as it did then. Ptolemy does not include or download Apple
  software.
- **Mac OS 9 on its own.** Not Classic inside Mac OS X: Mac OS 9.2.2 starts by itself, with sound, the network, 3D on
  the Radeon 9000 (RAVE and OpenGL) and, if you choose it, Glide on a Voodoo 5 beside it.
- **Faster than the fastest real G4, mostly.** In Geekbench 2 one emulated G4 scores up to about 5100 and two of
  them about 6100; the fastest real G4, a Power Mac G4 with two 1.42 GHz processors, averages about 1220. vecLib's
  FFT is only about as fast as on a real G4 (see [Known limitations](#known-limitations)).
- **3D on the Mac's GPU.** Halo, Doom 3, Unreal Tournament 2004 in Mac OS X; Unreal, Unreal Tournament, Tomb Raider,
  Carmageddon 2, F/A-18 Korea in Mac OS 9 - among those we tried.
- **At home on today's Mac.** The clipboard both ways (in Mac OS 9 too), files dropped onto the window, disk images
  inserted as USB disks, sound, the network and the Mac's camera in Photo Booth.
- **Several machines.** Each has its own disk, processor (G3 750, G4 7400, G4 7455, G4 7447A, Dual G4 for Leopard),
  graphics card and memory. Disks are sparse bundles: they take only the space they use.

## What's new in beta 6

<p align="center"><img src="assets/readme/beta6-mac-os-9.jpg" alt="Mac OS 9: Radeon 9000 for the desktop, RAVE and OpenGL; Voodoo 5 5500 for Glide" width="640"></p>

- **Mac OS 9.2.2.** Ptolemy installs it from your CD onto a disk it prepares with Apple's own driver from that CD, and
  starts it on a Power Mac G4 (Sawtooth) with a G4 7455 and a Radeon 9000. Sound, the network (DHCP), the Radeon's
  RAVE and ATI OpenGL work; display modes and the cursor come from Ptolemy's display driver for Mac OS 9.
- **Ptolemy Tools Classic**, in Mac OS 9's Extensions: the clipboard both ways (Cyrillic too, with the Cyrillic
  Language Kit installed), files to and from the Mac, an orderly shut down from Ptolemy's window.
- **3dfx Voodoo 5 5500.** A model of the VSA-100 for 3dfx's own Mac drivers: Glide games (Unreal, Unreal Tournament,
  Carmageddon 2, F/A-18 Korea) and 3dfx's RAVE and OpenGL. A Mac OS 9 machine has the Radeon 9000 by default; in its
  Settings (Graphics) it can take the Voodoo 5 beside the Radeon, as people had it, or the Voodoo 5 alone. With both,
  the Voodoo's picture appears when a game uses it, or with View › Voodoo5 Screen (Ctrl+Cmd+5). Its triangles are
  drawn on the Mac's GPU, in batches.
- **Radeon 9000.** The R200 family's 3D (vertex processing, texture units, fog, stipple) translated to Metal, for
  Jaguar, Mac OS 9 and, as an option, Tiger.
- **Jaguar 10.2 and Panther 10.3** install from their CDs and run with Ptolemy Tools: Jaguar on the Radeon 9000 (the
  only card its ATI driver knows), Panther on the Radeon 9700.
- **Processors by system**, as they boot to the desktop: Mac OS 9 and Panther on the G3, G4 7400 and G4 7455; Jaguar on
  all single processors; Tiger on the G3, G4 7400 and G4 7447A; Leopard on the G4 7400 and G4 7447A, one or two.
- **Faster AltiVec.** Epicycle keeps the AltiVec registers of a block in the Mac's NEON registers, in the PowerPC's byte
  order. FFmpeg's checkasm, x264's and dav1d's AltiVec tests pass bit for bit.
- **Apple Hardware Test** and Apple Service Diagnostic pass on the processor, floating point, AltiVec, caches and
  memory; tests that need hardware Ptolemy does not have (FireWire, a modem) fail with that reason.
- **Disks larger than 128 GiB** (LBA48).
- **Mac OS X 10.0 and 10.1, for the curious.** They install from their CDs and start on a Radeon 7500 (10.1) or the
  first Radeon (10.0). Their Server editions are recognised and named as such. Not tuned and not for everyday use:
  see [Mac OS X 10.0 and 10.1](#mac-os-x-100-and-101).
- **Doom 3 faster in Leopard.** A frame the game samples as a larger texture (its `_currentRender`) no longer forces a
  read-back from the GPU every frame: demo1 at 1024×768 on the Radeon 9700, 63 → 73 fps.
- **Textures with perspective on the Radeon 9000 in Mac OS 9.** ATI's RAVE sends vertices already in screen
  coordinates with their 1/W; they are now interpolated with it, as the card does. Carmageddon 2's roads and walls no
  longer smear and swim when the camera turns.
- **ATI's OpenGL in Mac OS 9 without the stalls.** When it needs the card idle, for instance before it reads pixels
  back, ATI's OpenGL renderer waits until the card reports its 2D and 3D engines idle and clean, polling up to a
  hundred times, a millisecond apart. The emulated Radeon reports that state, so such a wait does not stall: Terminus,
  which reads the frame to see whether the sun is in view, keeps 25 fps facing the sun.
- **Finer texture coordinates on the Voodoo 5.** S and T are iterated with 32 fraction bits, as W is: Unreal's distant
  mountains no longer swim as the camera moves.
- **Faster Glide frame-buffer writes on the Voodoo 5.** Games that draw straight into the Voodoo's 3D frame buffer
  (its linear frame buffer, raw 16-bit pixels) now write into memory of their own, written back to the card in bulk,
  instead of a trap for every word: Carmageddon 2's 3dfx version runs its menus at 30–40 frames a second and races at
  about 30.
- **Machines on an external disk** (asked on GitHub). File › Machines Folder… chooses the folder whose machines Ptolemy
  lists and where it makes new ones; it can be on an external disk. Machines made before stay where they are: to move
  one, quit Ptolemy and drag its .ptolemy folder to the new folder in the Finder.
- **Fixed:**
  - Time Machine in Leopard said "Time Machine could not be configured. The built-in network interface could not be
    found." The emulated Ethernet is now marked built-in, as a real Mac's firmware marks its own, so Time Machine
    backs up ([#8](https://github.com/dadanobel/ptolemy/issues/8)).

## Emulated, translated, native

Ptolemy is an emulator: Apple silicon cannot run PowerPC code, and every part of the Macs the systems see is modelled
in software. What makes it fast is where that work runs.

- **Emulated: the machine.** The board, disk, CD/DVD, USB, network, sound and the graphics cards (Radeon 9700,
  Radeon 9000, Voodoo 5) are models written for Ptolemy, close enough to the real hardware for the systems' own drivers.
- **Translated: the processor.** Epicycle compiles the systems' PowerPC code, kernels and Mac OS 9's nanokernel
  included, to ARM64 one block at a time and keeps the translations; an interpreter handles rare instructions and corner
  cases.
- **On the Mac's hardware.** The translated code runs on the Mac's CPU cores inside a Hypervisor.framework vCPU. The
  Mac's MMU does the PowerPC's address translation through page tables that mirror the system's, so a guest load or
  store is an ARM64 load or store and a byte swap. The graphics cards' drawing runs on the Mac's GPU: their vertex and
  fragment work becomes Metal shaders.
- **Added to the systems.** Ptolemy's display drivers for Mac OS X and Mac OS 9 (modes up to the window's size,
  cursor, gamma), which the firmware hands to the system, and Ptolemy Tools, Ptolemy Tools Classic in Mac OS 9
  (clipboard, file transfer, shut down), which Ptolemy.app installs with each machine. They talk to Ptolemy through
  private calls instead of emulated hardware. The systems' own files are not changed.

Hypervisor.framework gives the translated code a memory management unit and isolation; it does not run the systems' code
as it is, the way a virtual machine runs a guest made for the same processor. Rosetta 2 is the nearer comparison: it
translates an Intel app's code for macOS, while Epicycle translates a whole PowerPC system, kernel and drivers
included, on emulated hardware.

## How it differs from other emulators

Ptolemy is a PowerPC Mac built from scratch for Apple silicon. The processor translator, the PowerBook G4 and Power Mac
G4 boards with their disk, CD/DVD, USB, network and sound, the Radeon 9700, Radeon 9000 and Voodoo 5, and the tools
inside the systems are Ptolemy's own code, written from hardware documentation and from what the systems do; no code
from other emulators is included. The borrowed parts are the firmware, a fork of OpenBIOS, and the Voodoo 5's drivers
and ROM, 3dfx's own from its Macintosh CD (see [THIRD-PARTY.md](THIRD-PARTY.md)).

The usual way to run PowerPC Mac OS X on a Mac today is QEMU, directly or through UTM (SheepShaver runs Mac OS 9.0.4
and earlier, not Mac OS X). QEMU is a general-purpose emulator. Ptolemy is built around the G4 Macs and one kind of
host, and that is where its speed and its 3D come from:

- **Processor.** Epicycle generates ARM64 code directly, without an intermediate representation: PowerPC registers
  stay in ARM64 registers within a block, blocks are linked by direct branches, AltiVec runs on NEON, and floating
  point keeps PowerPC's rounding and FPSCR rules in translated code. It runs inside a Hypervisor.framework vCPU,
  where the Mac's MMU does the PowerPC's address translation, so a guest load or store is one ARM64 load or store
  and a byte swap. QEMU translates through its portable code generator (TCG) in an ordinary process and looks up
  every guest memory access in a software TLB.
- **Graphics.** Ptolemy's Radeons are close enough to the real cards for the systems' own ATI drivers, and its
  Voodoo 5 for 3dfx's: their command processors and 2D engines are modelled, and their 3D becomes Metal shaders.
  Quartz Extreme, Core Image, OpenGL, RAVE and Glide run on the Mac's GPU, with 3D drawn at 1.5 times the resolution
  the system asks for. QEMU's Mac board has a plain framebuffer: no Quartz Extreme, and OpenGL falls back to Apple's
  software renderer on the emulated processor.
- **Two processors.** Leopard runs on a Dual G4 with its own multiprocessor kernel and scheduler; Cinebench renders
  about 1.8 times faster with two.
- **At home on macOS.** A launcher in the style of macOS 26, sound through Core Audio, H.264 on the Mac's decoder
  through a QuickTime codec, the Mac's camera as a USB camera, the clipboard both ways, files dropped onto the
  window, and a web gateway that lets Safari open today's HTTPS sites.
- **Checked against the real thing.** The translator is tested instruction by instruction against its own
  interpreter and against Unicorn; Antiochus compares 438 OpenGL cases with Apple's software renderer in Tiger and
  Leopard.

On a MacBook Air with the M4, Tiger in Ptolemy scores about 5100 in Geekbench 2.2 and Leopard on a Dual G4 about
6100; the fastest real G4, a Power Mac G4 with two 1.42 GHz processors, averages about 1220, and Geekbench's
baseline, a Power Mac G5 at 1.6 GHz, scores 1000. Halo's built-in time demo runs at about 90 fps with 2× FSAA, and
Tiger reaches its desktop about 10 seconds after the machine starts.
Published Geekbench 2.2 results for Tiger in [QEMU 7.0 on an M1 Mac mini](https://browser.geekbench.com/geekbench2/2730728)
and [UTM 3.2.4 on an M1 Pro MacBook Pro](https://browser.geekbench.com/geekbench2/2730718) are 731 and 774. Those Macs
are older, but not seven times slower.

Ptolemy is deliberately narrower: the G4 Macs, Mac OS 9.2.2 and Mac OS X up to Leopard, one kind of host. QEMU runs
on almost any computer and starts many more systems, Linux among them.
[ppcosxkvm](https://github.com/linuxkid473/ppcosxkvm), a QEMU fork, also emulates the Radeon 9700 for the ATI driver,
starts Jaguar as well and runs on Linux and Intel computers; it is worth a look if you are not on Apple silicon.

## How it works

### The machines

For Mac OS X, Ptolemy emulates a 2005 15-inch PowerBook G4 (PowerBook5,8) with a 1.67 GHz G4 7447A,
a 167 MHz bus and up to 2 GB of memory.

The `Mac OS ROM` file that Mac OS 9 loads at startup doesn't recognize this PowerBook model.
To boot Mac OS 9, Ptolemy emulates an older Power Mac G4 (PowerMac3,1, Sawtooth) upgraded with
a G4 7455 processor card and a Radeon 9000 Mac Edition.

| Part | Model | Source |
|---|---|--- |
| CPU | Epicycle: G3 750, G4 7400, G4 7455, G4 7447A, two 7447A | `epicycle/` |
| PCI/AGP host | UniNorth: configuration space, BAR assignment, AGP GART | `src/board.c`, `src/firmware.c` |
| MacIO | KeyLargo: OpenPIC, VIA and PMU, DBDMA, Screamer sound | `src/platform.c`, `src/pmu.c`, `src/dma.c`, `src/audio.c` |
| Storage | ATA disk (LBA48), ATAPI CD/DVD-RW, USB mass storage | `src/ata.c`, `src/atapi.c`, `src/scsi.c`, `src/usb_msc.c` |
| USB | OHCI with HID keyboard, tablet and mouse; the Mac's camera as a UVC camera | `src/ohci.c`, `src/hid.c`, `src/input.c`, `src/usb_uvc.c` |
| Network | RTL8139 (Mac OS X), GMAC (Mac OS 9), user-mode NAT, a private LAN between machines | `src/net_rtl.c`, `src/net_gem.c`, `src/net_user.c`, `src/lan_switch.c` |
| Graphics | Optics: ATI Radeon 9700 (R300) and Radeon 9000 (RV250); 3dfx Voodoo 5 5500 (VSA-100) | `src/optics/`, `src/vsa100*.c` |
| Firmware | A fork of OpenBIOS (Open Firmware) | `firmware/openbios/` |

### Epicycle: the processor

<p align="center"><img src="assets/readme/beta6-epicycle.jpg" alt="Epicycle: PowerPC to ARM64, block by block" width="640"></p>

Epicycle translates PowerPC code to ARM64 one block at a time, without an intermediate representation: superblocks, a
register cache per block, blocks linked by direct branches, a jump cache for indirect branches, compares fused with
the branches that follow them. It runs the code inside a Hypervisor.framework vCPU, with the guest's memory mapped into
the vCPU's stage-2 address space. The PowerPC MMU (BATs, segment registers, the hashed page table) is modelled in
`mmu.c`; translated code checks its assumptions and exits to the interpreter for rare instructions and corner cases.
Device accesses leave the vCPU as stage-2 faults or hypercalls and are handled on the host. Floating point follows
PowerPC rounding and FPSCR rules; AltiVec runs on NEON: within a block
the AltiVec registers live in NEON registers, byte-reversed, and are swapped where they meet memory. Translations are
kept per BAT address space, so Mac OS 9's nanokernel can switch between its address spaces without throwing them
away. [epicycle/README.md](epicycle/README.md) has the details.

### Optics: graphics on Metal

<p align="center"><img src="assets/readme/beta6-optics.jpg" alt="Optics: PM4 commands to GPU state to Metal, for the Radeon 9000 and the Radeon 9700" width="640"></p>

Optics, the Radeon model, works at the level of the card's registers and command ring, so ATI's own drivers for
Mac OS X and Mac OS 9, OpenGL, RAVE and Quartz Extreme run as they would on the real card. The Radeon 9000 (R200)
has no programmable shaders: its fixed-function transform, lighting and texture stages are translated into the same
Metal shaders as the Radeon 9700's programs (`src/optics/r200.c`). Each draw the driver sends becomes one Metal draw:

- the card's vertex and fragment programs become Metal shaders, with fog, clip planes, logic ops and the other
  fixed-function stages built in; a draw whose shader is still compiling waits for it, and the programs are kept
  for the next start, so that the wait comes once;
- compute kernels decode textures on the GPU, DXT and YUV included;
- render targets are Metal textures that own the guest's video memory, and Hypervisor.framework's page protection
  tells Optics when the guest's CPU touches them; with FSAA they are multisampled and resolved on the GPU; 3D targets
  can be drawn at 1.5 or 2 times their size;
- the driver's fences and occlusion queries complete from Metal's completion handlers;
- the window presents through a `CAMetalLayer` at 60 Hz, scaled with MetalFX when it is larger than the picture.

The engine links Apple's frameworks only: no host OpenGL, no Vulkan layer, no shader cross-compiler.
[docs/metal.md](docs/metal.md) describes this in detail; [docs/graphics.md](docs/graphics.md) lists what the model
covers and what it does not cover yet.

### The Voodoo 5

<p align="center"><img src="assets/readme/beta6-metal.jpg" alt="Metal: the guest's 3D on the Mac's GPU, for the Radeon and the Voodoo 5" width="640"></p>

The VSA-100 model takes 3dfx's command FIFO, its 2D engine and its triangle setup as the card does. Triangles are
collected in batches and drawn by a Metal shader compiled from the same C as the CPU's reference path, so each pixel
gives the same bits either way (the host tests compare them). A batch keeps its pixels in Metal's memory until anything
else reads the card's memory - the CPU, the 2D engine, a texture download, the display - so the guest rarely waits for
the GPU. What the CPU writes straight into the
Voodoo's 3D frame buffer goes into memory of its own and reaches the card in bulk, before anything else touches it.

### Two processors (Dual G4)

<p align="center"><img src="assets/screenshots/leopard-dual-g4-cinebench.jpg" alt="Cinebench R10 in Leopard on Dual G4" width="640"></p>

A Leopard machine can have two G4 7447A, as in a dual-processor Power Mac G4. Each processor runs on its own host
thread, and guest code on both runs in parallel on two of the Mac's cores.

- **One engine lock.** A processor's thread holds it whenever it is outside guest code: translating, handling an exit,
  running a device model, walking page tables. So the translator and the devices are used by one thread at a time,
  as with one processor; the lock is first come, first served. A change the other processor must not run across
  (code being thrown away, a page leaving its tables, the timebase's coefficients) first stops it at a block boundary.
- **Leopard starts the second processor itself**, as on the real machine: it is held in reset until the kernel
  releases it through KeyLargo. The OpenPIC delivers interrupts and inter-processor interrupts to both. Both read one
  timebase; each has its own decrementer.
- **Memory order.** Apple silicon reorders memory more freely than a G4. While two processors run, the PowerPC's
  barriers become ARM barriers: `sync` is `dmb ish`, `eieio` `dmb ishst`, `isync` `dmb ishld` and `isb`, and
  `stwcx.` a compare-and-swap. Correctness tests (atomic counters, message passing, store buffering, the timebase seen
  from both processors) find zero violations, idle and under load.
- **Idle.** An idle processor naps, and its thread first polls for a short, adaptive moment before it sleeps, so a
  quick hand-over between the two does not wait for a thread to wake.

What it costs: single-threaded work runs as with one processor, multithreaded Cinebench renders 1.76–1.84× faster, idle
takes about 1 s of host CPU a minute more, OpenGL is about 5% lower. Two threads fighting over one lock are much
slower than on one processor: each hand-over crosses into the Mac. Tiger keeps one processor: its kernel wakes every
processor 100 times a second, idle or not.

The screenshot is from beta 4, a separate run: 1.76× with two processors. Its OpenGL score, 4684, is below that
session's 5601; results on the Air vary from run to run.

### Inside the systems: Ptolemy Tools

Ptolemy Tools run inside Mac OS X 10.2 to 10.5 and talk to the engine through private calls instead of emulated
hardware. The display driver, which the firmware hands to Mac OS X, gives display modes up to the window's size, a
hardware cursor and gamma. Ptolemy Agent, in the menu bar, carries the clipboard and files, restarts and shuts down the
system in order and, in Leopard, keeps the system from sleeping on its own. Ptolemy Video, a QuickTime codec, hands
H.264 to the Mac's decoder, and a small DrawSprocket helper lets full-screen games of the Mac OS 9 era show their
windows. Ptolemy.app installs the Tools into every new machine and updates them on machines made with an earlier beta;
Tools someone else put in that place are left alone. In Mac OS 9, Ptolemy Tools Classic (in the Extensions folder) carry
the clipboard both ways and files and shut the system down in order, and Ptolemy's display driver for Mac OS 9 gives its
display modes and cursor. The systems' own files are not changed.

### How it is tested

- `sh build.sh --test` builds the engine and runs its tests: the JIT against the interpreter, bare-metal PowerPC
  programs for the MMU and exceptions, each device model on its own, the graphics card's threads under
  ThreadSanitizer.
- **Antiochus**, in the Ptolemy Tools menu, runs CPU and GPU cases inside Mac OS X and compares every GPU image with
  Apple's software renderer.
- FFmpeg's checkasm and x264's and dav1d's AltiVec tests, with the macos-powerpc project's AltiVec patches, run
  bit for bit against the interpreter and against the C code.
- Apple Hardware Test and Apple Service Diagnostic run inside the machines; Voodoo 5 traces recorded from games are
  replayed frame by frame against the model.
- Each beta is measured against the one before with Geekbench 2, Cinebench R10 and Xbench, in the same window, one
  session after another.

## Components

| Name | What it is | Where |
|---|---|--- |
| **Epicycle** | PowerPC G3/G4 to ARM64 JIT that runs inside Hypervisor.framework; AltiVec on NEON | `epicycle/` |
| **Optics** | ATI Radeon 9700 (R300) and Radeon 9000 (R200) model: command processor, 2D engine, vertex and fragment programs and the R200's fixed-function stages translated to Metal. The systems' own ATI drivers drive it, so Quartz Extreme, Core Image, OpenGL and RAVE games run on the Mac's GPU | `src/optics/` |
| **Voodoo 5** | 3dfx VSA-100 model: command FIFO, 2D engine, triangle setup and pixel pipeline, triangles drawn on Metal; 3dfx's own Mac OS 9 drivers (Glide, RAVE, OpenGL) drive it | `src/vsa100*.c` |
| **Harmonics** | Screamer sound and its DBDMA channels, played through Core Audio | `src/audio.c`, `src/audio_macos.c` |
| Machine | PowerBook5,8 for Mac OS X and Power Mac G4 (PowerMac3,1) for Mac OS 9: G4 7447A or 7455, up to 2 GB, MacIO, PMU, ATA disk, ATAPI CD/DVD, USB keyboard, tablet, mouse and storage, RTL8139 and GMAC Ethernet with user-mode networking, NVRAM | `src/`, `include/` |
| Firmware | A fork of [OpenBIOS](https://github.com/openbios/openbios) (Open Firmware), built reproducibly | `firmware/openbios/` |
| Ptolemy Tools | Run inside Mac OS X 10.2 to 10.5: display driver (modes, hardware cursor, gamma), clipboard, file transfer, orderly restart and shut down, H.264 for QuickTime on the Mac's decoder, DrawSprocket games. Ptolemy Tools Classic and a display driver for Mac OS 9 | `guest/` |
| Ptolemy.app | Launcher: installs Mac OS 9.2.2 and Mac OS X from your own disc images, keeps several machines in a folder you choose, sets disk size, processor, graphics card and memory | `product/` |

Apart from the firmware and the Voodoo 5's drivers and ROM, which are 3dfx's own and come from its Macintosh CD,
everything in the machine was written for Ptolemy. Ptolemy contains no Apple software.
[THIRD-PARTY.md](THIRD-PARTY.md) lists every outside component, including test-only ones.

## Download

`Ptolemy-1.0b6.zip` on the [Releases](https://github.com/dadanobel/ptolemy/releases) page. You need:

- A Mac with Apple silicon and macOS 15 Sequoia or later.
- An image of your own install disc: Mac OS 9.2.2 (a retail or universal CD), Mac OS X Jaguar 10.2 or Panther 10.3
  (CD 1; Ptolemy asks for the next ones), Tiger 10.4 or Leopard 10.5 (DVD). Ptolemy does not include or download Apple
  software. Mac OS X 10.0 and 10.1 install too (their Server discs are recognised), but are not for everyday use:
  see [Mac OS X 10.0 and 10.1](#mac-os-x-100-and-101).

Unzip it and move Ptolemy.app to Applications. Ptolemy is signed ad hoc, not notarized by Apple, so macOS refuses to
open it the first time. Open System Settings → Privacy & Security and click Open Anyway next to the message about
Ptolemy, or remove the quarantine in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/Ptolemy.app
```

Then choose your disc image in Ptolemy (or drop it onto the window), set the disk size and start. The installer runs
in the window; when it restarts, Ptolemy copies Ptolemy Tools onto the new disk and starts the new system from it. For
Jaguar and Panther, Ptolemy asks for the next CD when the installer wants it. To update Tiger to 10.4.11, drop Apple's
Mac OS X 10.4.11 Combo Update (PPC) onto the window: it arrives on Tiger's desktop.

**Full screen.** View → Full Screen; Ctrl+Cmd+F leaves it. In full screen the top and bottom edges belong to the
system inside, so its own menu bar works as on a real Mac; hold Option at the top edge to bring up the Mac's menu bar.
While a machine runs, the Machine menu of Ptolemy's main window has its commands too - show it, pause, restart, shut
down, insert or eject a disk image, send and get files, full screen on or off - for when it is full screen on another
desktop.

### An image of your install disc

You need the disc and a CD/DVD drive, such as Apple's USB SuperDrive.

1. Insert the disc and open Disk Utility (Applications → Utilities).
2. Select the disc in the sidebar and choose File → New Image → Image from the disc (for example "Mac OS X Install
   DVD").
3. Choose the format DVD/CD master, no encryption, and save.

Ptolemy takes the resulting `.cdr` file, as well as `.dmg`, `.iso` and `.toast` images. A Mac OS 9 CD may be a plain HFS
disc; Disk Utility makes its image the same way. We do not recommend the Mac OS 9 image called
[macos-922-uni.zip](https://www.macintoshrepository.org/download.php?id=2102), nor install CDs made for one particular
Mac model.

## What has been tried

On a 13.6-inch MacBook Air with the M4 (10-core CPU and GPU, 24 GB), macOS 27, with Tiger 10.4.11 and Leopard 10.5 on
the G4 7447A. Mac OS 9.2.2 and its games, Jaguar and Panther were tried with this release; Unreal Tournament 2004,
Cro-Mag Rally, Office 2004 and the video with beta 5; Cinebench, Geekbench and Xbench in Leopard with beta 5 (the best
of up to four runs each), in Tiger with beta 4; Leopard, Dual G4 and Photo Booth with beta 4; Classic and SimCity 4
with beta 3, Halo with beta 1, Doom 3 with a build of the same day as beta 1, the others with builds of the weeks
before.

| Software | Result |
|---|--- |
| Mac OS X Tiger 10.4 | Installs from the retail DVD image; updates to 10.4.11 with the Combo update; Finder and Dock with Quartz Extreme |
| Mac OS X Leopard 10.5 | Installs from the DVD image; desktop with Quartz Extreme; System Preferences, Chess, Software Update |
| Halo (Universal) | Campaign plays. Built-in time demo at 800 × 600 with 2× FSAA and lens flares: 87–95 fps (two runs) |
| Doom 3 1.3.1 | Renders completely (ARB2 path). `timedemo demo1` at 1024 × 768 in Leopard: about 73 fps |
| Half-Life (Xash3D) | 1024 × 768: 430–650 fps, depending on the run |
| SimCity 4 | Starts from its disc image; tutorial cities render with their trees and buildings |
| Fallout 2 | 640 × 480 in 256 colours |
| Classic (Mac OS 9.2.2) | Starts in Tiger; Age of Empires plays |
| Cinebench R10 | Tiger: CPU 3138, OpenGL about 5200. Leopard: CPU 3194, OpenGL 5520. Leopard on Dual G4: x CPU 5771 (1.80×) |
| Geekbench 2.2 | Tiger 5084, Leopard 5111, Leopard on Dual G4 6097 (a real dual 1.42 GHz Power Mac G4 averages about 1220) |
| Xbench 1.3 | Tiger: User Interface 294, OpenGL 212, vecLib FFT 66. Leopard: CPU 155.8, Floating Point Basic 97.5, vecLib FFT 73.4 |
| Photo Booth (Leopard) | Sees the Mac's camera as a USB camera |
| Unreal Tournament 2004 (Leopard) | ONS-Torlan at 1024 × 768: 71–74 fps |
| Quake 3 Arena 1.32 | Plays in Tiger. `timedemo four` at 1024 × 768, high quality (texture detail and geometry at maximum, trilinear, 32-bit), sound off, after a warm-up run: 438–455 fps on one G4 7447A with the Radeon 9700, 752–785 fps on Dual G4 with `r_smp 1`, 421–431 fps with the Radeon 9000 |
| Cro-Mag Rally | Full screen through *DrawSprocket Games* in the Ptolemy menu |
| Microsoft Office 2004 | Installs and runs in Leopard |
| QuickTime Player | 1080p H.264 at 30 fps, no frames dropped |

For scale in Quake 3: reviews of 2002–2003 measured a Radeon 9700 Pro in the fastest Windows PCs of the day at about
240–300 fps at 1024 × 768 with maximum quality ([pcstats](https://pcstats.com/articles/1240/10.html),
[Guru3D](https://www.guru3d.com/review/3d-prophet-radeon-9800-pro-review/page-13/),
[Tom's Hardware](https://www.tomshardware.com/reviews/ati-radeon-9700-pro,505-12.html)), and a dual 1.25 GHz Power Mac
G4 (2003) with a GeForce 7800 GS, the fastest AGP card such a Mac takes, is reported at 227 fps
([Vogons](https://www.vogons.org/viewtopic.php?p=1017097)). Demos, sound and drivers differ between these runs; the
numbers give the order of magnitude.

| Software (Mac OS 9.2.2) | Result |
|---|--- |
| Mac OS 9.2.2 | Installs from the CD; Finder, sound, network (DHCP), Ptolemy Tools Classic |
| Unreal | Glide on the Voodoo 5: the flyby |
| Unreal Tournament 348 | Glide on the Voodoo 5, RAVE on the Radeon 9000: plays, 40–50 fps |
| Tomb Raider: The Last Revelation | Radeon 9000 (OpenGL): textured. On the Voodoo 5 through 3dfx's OpenGL: without textures |
| Carmageddon 2 | Glide on the Voodoo 5: races at about 30 fps; RAVE on the Radeon 9000 |
| F/A-18 Korea | Glide on the Voodoo 5: flies |
| Cinebench 2000 | Runs on the Radeon 9000 and the Voodoo 5; on the Voodoo 5 its OpenGL window is foggy, as on the real card |
| Terminus | Radeon 9000 (OpenGL): plays at 25 fps, the sun's glare included |
| Zoo Tycoon | Plays |
| Apple Hardware Test, MacTest Pro | Pass, but tests of hardware that is not modelled |

Everything else is untested. Reports are welcome.

## Mac OS X 10.0 and 10.1

These two are in Ptolemy so that every PowerPC release of Mac OS X can start. They are not meant for real work, and
Ptolemy adds a note saying so to any machine it creates for them. For real use, choose Tiger or Leopard, which are
the best tested, or Mac OS 9.2.2. Jaguar and Panther work too, but have not been tuned in detail.

Why 10.0 and 10.1 are best left as curiosities:

- **10.0 was barely finished.** Apple released Cheetah in March 2001 for $129, after a public beta. At launch it
  could not play DVDs or burn discs (burning audio CDs arrived with 10.0.2, two months later). Its interface was slow,
  kernel panics were common, printer support was thin and few applications ran natively. New Macs still started
  Mac OS 9 by default. It is often called a paid beta, and fairly so.
- **Apple admitted it with 10.1.** Puma followed six months later, in September 2001, free for every 10.0 owner, with
  DVD playback, easier burning and a faster interface. Even so, 10.1 lacks much of what later software expects.
- **Every window is composited by the CPU.** Quartz Extreme, which hands this work to the graphics card, came only with
  10.2. On 10.0 and 10.1 the emulated G4 composites every window in software, so your Mac's GPU helps much less than
  it does with later systems.
- **Drivers from 2001.** Their ATI drivers know only the cards of that time and use the old NDRV display path. Ptolemy
  shows them a Radeon 7500 (10.1) or the original Radeon (10.0), a thin, untuned layer over its Radeon 9000 model.
  Their kernels predate the G4 7447A, so the machine uses a 7400 (G4) or 750 (G3) processor profile instead. They have
  no driver for Ptolemy's USB tablet or its RTL8139 card, so the mouse is relative and must be captured in the window,
  and the network goes through the built-in GMAC.
- **No Ptolemy Tools.** The oldest Tools need 10.2, so there is no shared clipboard and no file transfer.

### Mac OS X Server 10.0 and 10.1

A Mac OS X Server disc is the client system of the same version with the server software on top. Ptolemy recognises
it by the `ServerVersion.plist` beside `SystemVersion.plist` and names it as such ("Mac OS X Server 10.1 (5K10)", a
machine called "Puma Server"). Everything else - processor, graphics card, mouse, network, the missing Tools - is
the same as for the client 10.0 or 10.1 above. The 10.1 Server disc (5K10) is recognised; installing it and 10.0
Server have not been tried yet.

### A private network between machines

Each machine normally has a network of its own: Ptolemy's NAT, which gives it its address (DHCP) and DNS and leads to
the Internet. Machines on it do not see one another, so a Mac OS X Server cannot serve a client there. For that, set
**Network: Private LAN between machines** in each machine's Settings. Every machine set so is on one Ethernet network,
a switch on your Mac (`ptolemy-lan`, `src/lan_switch.c`, no privileges). Nothing on it gives addresses or DNS but what
a machine on it serves, and each machine keeps the same MAC address from start to start.

The switch also has an **Internet port**: Ptolemy's NAT without its DHCP, which serves only the machine that uses the
address 10.77.0.15 (router 10.77.0.2). The server takes that address beside its own and shares it with its clients,
as a server with a second card would: the clients reach the Internet only through the server.

For a server and a client (Mac OS X Server 10.1, with its one card, en0):

1. On the server, set a manual address in System Preferences → Network, for example 192.168.10.1, mask
   255.255.255.0, router 10.77.0.2, with itself as the DNS server.
2. Give it the Internet port's address and share it, in Terminal as root:

   ```sh
   ifconfig en0 alias 10.77.0.15 netmask 255.255.255.0
   route add default 10.77.0.2            # if the router field did not already
   sysctl -w net.inet.ip.forwarding=1
   sysctl -w net.inet.ip.redirect=0
   natd -alias_address 10.77.0.15
   ipfw add 100 divert natd ip from 192.168.10.0/24 to not 192.168.10.0/24 out via en0
   ipfw add 110 divert natd ip from not 192.168.10.0/24 to 10.77.0.15 in via en0
   ```

   These last until the server restarts; a StartupItem can run them at every start.
3. Turn on its DHCP service (Server Admin, DHCP/NetBoot) for a range such as 192.168.10.100-192.168.10.200, with
   192.168.10.1 as router and DNS server, and its DNS service, forwarding to a public DNS server such as 1.1.1.1.
4. Leave the client on DHCP. It gets its address, router and DNS from the server, and the Internet through it.

The switch starts with the first machine and leaves half a minute after the last. Tested so far with the switch's own
checks (two machines, the server's ARP and a DNS query to 1.1.1.1 through the Internet port) and with engines joining
it; a booted server and client, and the natd steps above on 10.1, have not been tried yet.

## Classic Environment

You can download a Mac OS 9.2.2 System Folder for Mac OS X Tiger from the Internet (for example, the “Classic folder”
archive from Macintosh Repository) and install it:

1. Unpack the archive on your Mac with The Unarchiver or StuffIt Expander. They keep the files’ resource forks, which
   Mac OS 9 needs.
2. In Finder, Control-click the unpacked folder and choose Compress. Finder’s zip keeps the resource forks.
3. In Ptolemy, choose Media › Insert Disk Image… and select the zip. Tiger shows it as a disk with the zip’s name.
4. In Tiger, drag the System Folder from that disk onto Tiger’s disk.
5. Open System Preferences › Classic, select that System Folder and click Start.

Don’t drag Mac OS 9 files onto Ptolemy’s window: that copy loses their resource forks.

## Known limitations

- **Voodoo 5.** Glide and RAVE are complete enough for the games above; 3dfx's OpenGL in a window is foggy, as on the
  real card. SLI is modelled, but no game we tried turns it on. With the Radeon 9000 and the Voodoo 5 together in
  Mac OS 9, icons can move to the Voodoo's second "monitor", where the pointer may not work properly. For full
  stability use one card or the other.
- **Quake 3 in Mac OS 9.** Quake 3 Arena can quit with "an error of type 3" when its video mode changes in the game,
  with either recommended install CD and with or without the Voodoo 5. Quit and restart Quake 3 after changing the
  mode. Quake 3 for Mac OS X runs well (tested in Jaguar).
- **Graphics.** Every case of the OpenGL comparison test matches Apple's software renderer, but some details are
  approximate: edge flags in wireframe mode (every edge is drawn), the R300's 3- and 6-sample FSAA modes (drawn with
  4 samples) and its exact sample positions. See [docs/graphics.md](docs/graphics.md).
- **Video memory.** Tiger gets 128 MB of video memory by default, as in beta 4: with 256 MB a freshly installed Tiger
  could stop at startup with a kernel panic (GitHub issue on 1.0b5). Tiger and Leopard can choose 128 or 256 MB in a
  machine's Settings (Video Memory); Leopard has 256 by default.
- **Mac OS 9 disk size.** A Mac OS 9 machine's disk is at most 128 GB. Its disk driver comes from your install CD,
  and these drivers are not known to address more (28-bit ATA); Mac OS 9.2.2 also cannot start up from a volume
  larger than about 190 GB. Mac OS X machines go up to 2047 GB.
- **Sleep.** Mac OS X cannot sleep in Ptolemy: Tiger stops, Leopard hangs; Mac OS 9 has no Energy Saver. In Tiger, set
  Energy Saver to never put the computer to sleep; in Leopard, Ptolemy Tools keep the system from sleeping on its own.
- **Classic.** Classic (Mac OS 9 inside Tiger) needs a Mac OS 9.2.2 System Folder that you bring into Tiger yourself,
  in a disk image or a StuffIt archive (files dropped one by one lose their resource forks); Ptolemy does not include
  one. The first start takes about two minutes. As on real Macs, Classic hands OpenGL to Mac OS X's OpenGL, and RAVE
  goes through Apple's Classic RAVE, which draws with it, so 3D games in Classic should draw on the Radeon model; that
  has not been checked yet. Glide does not run in Classic. Mac OS 9 itself runs as its own machine.
- **Jaguar and Panther** work, with Ptolemy Tools, the keyboard, the tablet and the network, but are not tuned in detail
  as Tiger and Leopard are.
- **Machines on an external disk.** Keep that disk connected while its machines run. Duplicate and disk resizing
  copy the whole disk on Mac OS Extended volumes (on APFS they are instant).
- **NVRAM.** Mac OS X's NVRAM is emulated as the Core99 flash it expects. The first start of a machine made with an
  earlier beta converts its NVRAM file once and keeps the original next to it as `nvram.bin.legacy`. Ptolemy chooses
  the startup disk itself, so Startup Disk has no effect.
- **Files.** Files dropped onto the window arrive without resource forks, type and creator. One file can be up to 4 GB.
- **Benchmarks.** Most code runs several times faster than on a real G4, vecLib's FFT only about as fast: in Leopard,
  Xbench's vecLib FFT scores up to 73, a 1.33 GHz iBook G4 about 71.
- **Dual G4.** Leopard only (Tiger wakes every processor 100 times a second, which costs a second processor its idle
  time). Threads that hand one lock back and forth are much slower than on one processor, and software that shares
  memory without the PowerPC's barriers can misbehave more often than on a real dual G4.
- **Video.** Ptolemy Video decodes H.264 for QuickTime; other codecs run on the emulated G4 as before.
- **Mouse in games.** When a game switches the display mode, Ptolemy captures the mouse: Ctrl+Option or Cmd+Tab
  releases it, a click captures it again. A captured mouse can feel fast; lower the game's own mouse sensitivity.

- **Not available:** two CPUs in Tiger, a G5, CD audio, game controllers, sound input, incoming network connections.

## Plans

1.0: what beta 6 left open, and polish. A multi-processor Power Mac G5 in 1.1.

## Building

You need the Xcode command line tools and Python 3.

```sh
sh build.sh --test        # the engine (build/ptolemy-engine) and its tests
```

The firmware ROM, Ptolemy Tools and the app have their own steps: see [docs/building.md](docs/building.md).

## Documentation

- [docs/architecture.md](docs/architecture.md): how the pieces fit together
- [docs/building.md](docs/building.md): building the engine, the ROM, Ptolemy Tools and Ptolemy.app
- [docs/metal.md](docs/metal.md): how Ptolemy uses Metal
- [docs/graphics.md](docs/graphics.md): what the Radeon and Voodoo models cover and what they do not cover yet
- [epicycle/README.md](epicycle/README.md): the CPU engine and its tests

## License

GPL-2.0-or-later. See [LICENSE](LICENSE). Mac OS X, Metal, Halo, Doom 3 and the other names above are trademarks of
their owners; Ptolemy is not affiliated with Apple or with any of them.
