
## How it works

This project implements a classic Breakout arcade game using Verilog on the Tiny Tapeout VGA Playground.

The game generates a 640x480 VGA display with a paddle, bouncing ball, colored bricks, score, and remaining lives.

The main features include:

- VGA video output with 2-bit RGB color channels.
- Paddle movement controlled by a gamepad.
- Ball movement and collision detection with walls, bricks, and the paddle.
- Four rows of ten destructible bricks.
- Score tracking when bricks are destroyed.
- Three lives per game.
- Multiple levels with increasing ball speed.
- Sound effects for collisions and lost lives.

The design uses a VGA synchronization generator to produce horizontal and vertical synchronization signals. Game logic updates once per video frame.

When all bricks are destroyed, a new level begins with a faster ball. The game ends when all three lives are lost.

## How to test

1. Open the project in the Tiny Tapeout VGA Playground.
2. Run the simulation.
3. Click the gamepad icon in the upper-right corner to enable gamepad mode.
4. Click the game screen to activate keyboard controls.
5. Use the following controls:

   - Left Arrow: Move the paddle left.
   - Right Arrow: Move the paddle right.
   - Up Arrow: Launch the ball.

6. Bounce the ball using the paddle to destroy all the bricks.
7. Hit the ball near the edges of the paddle to change its bouncing angle.
8. Clear all bricks to advance to the next level.

The player starts with three lives. Missing the ball costs one life.

## External hardware

The project supports the following external hardware:

- Tiny VGA PMOD: Displays the game on a VGA monitor.
- Gamepad PMOD: Provides game controls.
- VGA monitor: Displays the game graphics.
- Audio output: Provides simple game sound effects.

For simulation, the Tiny Tapeout VGA Playground can be used without physical external hardware.

### Pin assignments

Dedicated inputs:

- ui[4]: Gamepad latch
- ui[5]: Gamepad clock
- ui[6]: Gamepad data

Dedicated outputs:

- uo[0]: Red 1
- uo[1]: Green 1
- uo[2]: Blue 1
- uo[3]: VGA vertical sync
- uo[4]: Red 0
- uo[5]: Green 0
- uo[6]: Blue 0
- uo[7]: VGA horizontal sync

Bidirectional pins:

- uio[7]: Audio output

All other pins are unused.
