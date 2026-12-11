<!---
This file is used to generate your project datasheet.
-->

## How it works

This chip recognises a digit (0 to 9) drawn on a 5x7 grid, using a small spiking neural network. It has one layer of 10 leaky integrate-and-fire (LIF) neurons, one per digit, and 350 fixed weights from -3 to 3.

Time runs in steps of two video frames. Every lit pixel sends a spike on every second step, and neighbouring pixels take turns. In each step, every neuron:

1. leaks: it loses a fraction of its potential (one eighth by default);
2. integrates: it adds the weights of the pixels that spiked (the potential never goes below 0);
3. fires if the potential reaches the threshold (24 by default), and then subtracts the threshold.

After 16 steps the neuron with the most spikes wins, and a tie goes to the higher potential. The answer is shown and a new window starts. If no neuron fired, the answer is "?".

One shared adder computes all 350 synapses, one per clock, while the screen is not being drawn. The weights were trained offline and are built into the logic.

Three settings can be changed while it runs:

| Setting | Values | After reset |
|---|---|---|
| T, threshold | 12, 24, 36, 48 | 24 |
| L, leak per step | 1/32, 1/16, 1/8, 1/4 | 1/8 |
| F, synapse faults | none, 1/8, 1/4, 1/2 | none |

A synapse fault means that a spike is lost at one synapse. A pseudo-random generator makes a new choice for every synapse in every step, so this imitates unreliable synapses rather than permanently broken ones.

The screen shows the drawing on the left. On the right, each neuron has a row with its potential, the threshold line and its spike count. The three settings and the answer are at the bottom right.

## How to test

Connect a VGA screen and a gamepad, and use a 25.175 MHz clock. After reset the grid is empty and the answer is "?".

- Start: load the next example digit. Press it ten times to see 0 to 9.
- Arrows: move the cursor.
- A: draw or erase a pixel. Hold A and move to draw a line.
- B: clear the grid.
- L and R: lower and raise the threshold.
- Y and X: weaken and strengthen the leak.
- Select: change the fault rate.

The answer updates about twice per second. Draw digits that fill the full height of the grid for the best results.

The design also runs in the Tiny Tapeout VGA Playground. Turn on gamepad mode, click the screen, and use the arrow keys, A, B, L, R, X, Y, T for Start and S for Select.

### Without a screen or gamepad

1. Set ui[2] (Fast Mode) to 1. An answer then takes about 6000 clocks, or 0.24 ms. The neuron bars on the screen are not valid in this mode.
2. Shift in 41 bits on ui[1], one for each rising edge of ui[0]. Keep each clock level for at least 3 chip clocks. The order is threshold (2 bits), leak (2), faults (2), all most significant bit first, and then the 35 pixels row by row from the top left. Always send all 41 bits.
3. Wait until uio[4] has flipped twice. The first answer may belong to a partly loaded drawing.
4. Read the answer on uio[3:0]. The value 10 means that no neuron fired.

The test in `test/test.py` uses exactly this method.

## External hardware

- Tiny VGA Pmod and a VGA monitor
- Gamepad Pmod and a gamepad
- Or only a microcontroller on the serial pins
- Optional: audio Pmod on uio[7], which clicks when neurons fire
