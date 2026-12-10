<!---
This file is used to generate your project datasheet.
-->

## How it works

This chip recognises a digit (0 to 9) drawn on a 5x7 grid, using a small spiking neural network. It has one layer of 10 leaky integrate-and-fire (LIF) neurons, one per digit, and 350 fixed weights from -3 to 3.

Time runs in steps of two video frames. Every lit pixel sends a spike on every second step, and neighbouring pixels take turns. In each step, every neuron:

1. leaks: its potential drops by one eighth;
2. integrates: it adds the weights of the pixels that spiked (the potential never goes below 0);
3. fires if the potential reaches the threshold of 24, and then subtracts 24.

After 16 steps the neuron with the most spikes wins, and a tie goes to the higher potential. The answer is shown and a new window starts. If no neuron fired, the answer is "?".

One shared adder computes all 350 synapses, one per clock, while the screen is not being drawn. The weights were trained offline and are built into the logic.

The screen shows the drawing on the left. On the right, each neuron has a row with its potential, the threshold line and its spike count. The answer is at the bottom right.

## How to test

Connect a VGA screen and a gamepad, and use a 25.175 MHz clock. After reset the grid is empty and the answer is "?".

- Start: load the next example digit. Press it ten times to see 0 to 9.
- Arrows: move the cursor.
- A: draw or erase a pixel. Hold A and move to draw a line.
- B: clear the grid.

The answer updates about twice per second. Draw digits that fill the full height of the grid for the best results.

The design also runs in the Tiny Tapeout VGA Playground. Turn on gamepad mode, click the screen, and use the arrow keys, A, B, and T for Start.

## External hardware

- Tiny VGA Pmod and a VGA monitor
- Gamepad Pmod and a gamepad
- Optional: audio Pmod on uio[7], which clicks when neurons fire
