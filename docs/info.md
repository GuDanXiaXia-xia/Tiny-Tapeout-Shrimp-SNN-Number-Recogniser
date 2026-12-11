## How it works

Draw a digit on a 12x12 grid with a gamepad. A small convolutional neural network (CNN) on the chip says which digit it is, 60 times per second, and shows the score of every digit on a VGA screen.

The network has two layers:

1. **Filters.** 20 filters of 4x4 weights (each from -3 to 3) slide over the drawing, at 9x9 positions. A filter "fires" at a position when the sum of its weights on inked pixels reaches the threshold of that filter.
2. **Scores.** The 9x9 positions are split into 3x3 regions. Every time a filter fires, one trained weight (-1, 0 or 1), chosen by filter, region and digit, is added to the score of that digit. The digit with the highest score wins.

There are 320 filter weights and 1800 score weights, all stored as logic.

**No multiplier, no image memory addressing.** The drawing is kept in a ring of 12 rows of 12 bits. Every clock the ring moves one row, and after 12 rows it also moves one column. So a fixed 4x4 window sees every position once in 144 clocks. Pixels are 0 or 1, so a filter sum is just a count of inked pixels under each weight bit. One pass per filter and digit takes 144 clocks, and all 200 passes (34,560 clocks) fit between two frames.

### Accuracy

The weights were trained on the MNIST handwritten digits, scaled to 12x12, plus simple "gamepad style" digits made of straight lines.

| Test | Right |
|---|---|
| MNIST test set (10,000 digits, scaled to 12x12) | 94.8% |
| Same digits, tilted by up to 15 degrees | 87.8% |
| Line drawings in styles the network never saw (from a separate training run) | about 88% |
| The 10 example digits (Start button) | 10 of 10 |

For comparison: guessing gives 10%, and a large floating-point CNN on the same 12x12 images gives about 98.8%.

### Broken weights

Press Select to set some of the score weights to 0, as if those memory cells were broken: none, 1/8, 1/4 or 1/2. The same weights break every time. On the MNIST test set the chip is then right for 94.8%, 93.2%, 91.8% and 81.6% of the digits.

## How to test

**With a gamepad (Tiny Tapeout gamepad Pmod) and a VGA screen:**

| Button | Action |
|---|---|
| Arrows | Move the yellow cursor (hold to keep moving) |
| A | Draw or erase at the cursor. Hold A and move to draw a line |
| B | Clear the drawing |
| Start | Load the next example digit (0 to 9) |
| L / R | Show where one of the 20 filters fires (orange dots). Go past 19 or 0 to hide them |
| Select | Broken weights: none, 1/8, 1/4, 1/2 (red box under the grid) |

The right side shows the score of each digit (green = the answer) and the answer in large figures. A score below 0 shows no bar.

**Without a screen:** after reset, send the 144 pixels on `ui[1]`, row by row, top left first, one pixel per rising edge of `ui[0]`. Keep the edges at least 320 clocks apart. `uio[3:0]` is the answer (10 = empty drawing), and `uio[4]` flips at every new answer. Wait for two flips after the last pixel. The next 144 pixels draw over the old ones.

Set `ui[2]` = 1 to run the network again as soon as it finishes (about 35,000 clocks), instead of once per frame. The screen is not valid in this mode.

Use a 25.175 MHz clock for the screen.

## External hardware

- Tiny VGA Pmod and a VGA screen
- Tiny Tapeout gamepad Pmod (or a microcontroller that sends the pixels on `ui[0]` and `ui[1]`)
