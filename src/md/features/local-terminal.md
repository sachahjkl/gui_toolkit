# A local terminal

A program runs a shell, or a command, on this machine, in a pseudo-terminal, and shows it in `gt:term`'s grid. plume
runs its recipes and a shell in it; Tower logs an agent in through it; any program that wants a terminal gets the same
one. Before, only Tower had a terminal, and its pseudo-terminals ran on the opencode server, far away.

## The parts

- **`gt:pty`: the pseudo-terminal and its child.** Linux opens a pseudo-terminal (`openpty`), and its child becomes a
  session leader with the terminal as its controlling one (`setsid`, `TIOCSCTTY`), in a process tree that ends with the
  program (src/md/features/process-trees.md). Windows makes a pseudo console (`CreatePseudoConsole`) and gives it to
  the child through its attribute list. One API: `start` (a command, its folder, its environment, a size), `read` and
  `write` on a worker, `resize`, `stop`, the exit code.
- **`gt:vt`: the emulation.** libghostty-vt, Ghostty's terminal emulation, as Tower already uses it: the bytes of the
  child go in, a grid of cells, a scrollback, modes and a selection come out, and its encoders turn keys and the mouse
  into bytes as Ghostty does. It moves from Tower into the toolkit: its binding, its pinned build (Ghostty by commit,
  Zig by version and SHA-256), and the `term.Source` that reads its cells. Tower then takes it from here.
- **`gt:term`: the grid on the screen**, as it is (src/md/features/term-rows.md, term-resize.md).
- **`ui`'s side: a `Local_Terminal`** joins the three: a reader thread per child posts what it read to the interface's
  thread, which feeds the emulation and asks a frame; the grid's keys go to the child; the size goes to the child once
  the grid rests (term-resize.md); the end of the child is posted with its code.

## Decisions

- **One emulator, Ghostty's.** It is the one whose answers programs expect (Tower measured it), fast, and its C API is
  stable since its tag `vt-1.0.0`. Refused: an emulator of our own (years of edge cases); a second one per program.
- **Built once, in the toolkit's prebuilt native libraries.** libghostty-vt is built by Zig, pinned, into the archives
  the toolkit's release publishes and the Nix package the cache holds, beside `gt_native`: a program's CI downloads it
  and builds nothing (the rule since the toolkit's v0.375). Zig is needed only where the toolkit builds its natives.
- **The interface never waits.** Reading the child blocks: a thread per child. Writing can block when the child does
  not read: the keys go to a queue that the same thread writes. Start and stop run on a chore.
- **The size goes at rest**, once (`gt:term`'s rule): a shell paints its whole screen for each size it takes.
- **The child ends with the program**: its process tree (Linux: its group; Windows: a job object), so a shell left open
  is never orphaned.

## Refused

- **A terminal per program** (Tower's own, plume's own): the same edge cases solved twice, and drifting apart.
- **A pipe instead of a pseudo-terminal for the recipes**: a compiler and a shell then believe they write to a file:
  no colours, buffered output that comes late, no line editing, no `isatty`.
