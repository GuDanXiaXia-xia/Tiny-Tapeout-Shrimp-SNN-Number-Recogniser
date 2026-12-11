/*
 * Copyright (c) 2026 Zhehai Chen
 * VGA and gamepad example code: Copyright (c) 2025 Uri Shaked
 * SPDX-License-Identifier: Apache-2.0
 *
 * CNN DIGIT RECOGNISER - draw a digit on a 12x12 grid, and a small convolutional
 * neural network (CNN) tells you 60 times per second which digit it sees.
 *
 * How to use (VGA Playground):
 *   1. Click the gamepad icon (top right), then click on the screen.
 *   2. Arrow keys = move (hold to keep moving), A = draw or erase (hold A and move to
 *      draw a line), B = clear, T (Start) = load the next example digit.
 *   3. L / R = look at what each of the 24 filters finds in your drawing.
 *   4. S (Select) = break some of the weights: none, 1/8, 1/4, 1/2.
 *
 * Screen: left = drawing, with a yellow dot wherever the selected filter finds its
 * pattern. Right = the score of each digit. Below = the answer, and F = broken weights.
 *
 * How it works:
 *   1. 24 filters of 4x4 weights (-3 to 3) slide over the drawing. A filter "fires" at
 *      a position if its sum reaches the threshold of that filter.
 *   2. The 9x9 positions are divided into 3x3 regions. Every firing adds one trained
 *      weight (-1, 0 or 1), chosen by filter, region and digit, to the score of the digit.
 *   3. The digit with the highest score wins.
 * The drawing moves in a ring: one row per clock, and one column further after 12 rows.
 * So a fixed 4x4 window sees every position once in 144 clocks, without any selector.
 * One pass per filter and digit: 24 x 10 x 144 = 34,560 clocks, between two frames.
 *
 * Without a screen: after reset, send the 144 pixels on ui[1], row by row, one per rising
 * edge of ui[0], at least 320 clocks apart. uio[3:0] is the answer (10 = empty drawing)
 * and uio[4] flips at every new answer. Wait for two flips after the last pixel.
 * ui[2] = 1 runs at full speed (the screen is then not valid).
 */

`default_nettype none

module tt_um_shrimp_snn (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  localparam [3:0] NO_ANSWER = 10;
  localparam [4:0] LAST_FILTER = 19;
  localparam [4:0] NO_FILTER = 20;

  // VGA signals
  wire hsync, vsync, video_active;
  wire [9:0] pix_x, pix_y;
  reg [1:0] R, G, B;

  // Tiny VGA Pmod
  assign uo_out = {hsync, B[0], G[0], R[0], vsync, B[1], G[1], R[1]};

  hvsync_generator vga_sync_gen (
      .clk(clk),
      .reset(~rst_n),
      .hsync(hsync),
      .vsync(vsync),
      .display_on(video_active),
      .hpos(pix_x),
      .vpos(pix_y)
  );

  // Gamepad Pmod
  wire inp_b, inp_y, inp_select, inp_start, inp_up, inp_down, inp_left, inp_right;
  wire inp_a, inp_x, inp_l, inp_r, inp_present;

  gamepad_pmod_single driver (
      .rst_n(rst_n),
      .clk(clk),
      .pmod_data(ui_in[6]),
      .pmod_clk(ui_in[5]),
      .pmod_latch(ui_in[4]),
      .b(inp_b),
      .y(inp_y),
      .select(inp_select),
      .start(inp_start),
      .up(inp_up),
      .down(inp_down),
      .left(inp_left),
      .right(inp_right),
      .a(inp_a),
      .x(inp_x),
      .l(inp_l),
      .r(inp_r),
      .is_present(inp_present)
  );

  wire frame_tick = (pix_x == 0) && (pix_y == 480);  // once per frame, after drawing
  wire line_tick = (pix_x == 640);                   // once per line, after drawing
  reg [3:0] show_row;                                // row of 32 lines that comes next

  // ---------------------------------------------------------------------------
  // Drawing: a ring of 12 rows. At phase (y, x), ring[i][j] is pixel (y+i, x+j).
  // ---------------------------------------------------------------------------
  reg [11:0] ring[0:11];
  reg [3:0] y, x;
  wire last_y = (y == 11);
  wire last = last_y && (x == 11);
  wire pixel = ring[0][0];

  // Operations on the drawing take one turn of the ring (144 clocks)
  reg op_clear, op_load, op_paint, op_serial, op_run;
  reg paint;                // value to draw
  reg [3:0] cur_x, cur_y;   // cursor
  reg cur_pixel;            // pixel under the cursor
  reg any_pixel, not_empty;
  wire at_cursor = (y == cur_y) && (x == cur_x);
  wire op_wait = op_clear | op_load | op_paint;
  wire font_dot;

  reg new_pixel;
  always @(*) begin
    new_pixel = pixel;
    if (op_run) begin
      if (op_clear) new_pixel = 0;
      else if (op_load) new_pixel = font_dot;
      else if (at_cursor) new_pixel = paint;
    end
  end

  integer i;
  always @(posedge clk) begin
    for (i = 0; i < 11; i = i + 1) ring[i] <= ring[i+1];
    ring[11] <= {new_pixel, ring[0][11:1]};
    if (at_cursor) cur_pixel <= new_pixel;
  end

  always @(posedge clk) begin
    if (~rst_n) begin
      y <= 0;
      x <= 0;
      any_pixel <= 0;
      not_empty <= 0;
    end else begin
      y <= last_y ? 4'd0 : y + 4'd1;
      if (last_y) x <= last ? 4'd0 : x + 4'd1;
      any_pixel <= last ? 1'b0 : any_pixel | new_pixel;
      if (last) not_empty <= any_pixel | new_pixel;
    end
  end

  // ---------------------------------------------------------------------------
  // Gamepad and serial input
  // ---------------------------------------------------------------------------
  reg [3:0] example;        // next example digit for Start
  reg [1:0] set_fault;      // broken weights: none, 1/8, 1/4, 1/2
  reg [4:0] view;           // filter on the screen
  reg [5:0] keys_prev;
  reg [3:0] hold;           // how long an arrow key has been held
  wire [5:0] keys = {inp_select, inp_l, inp_r, inp_start, inp_a, inp_up | inp_down | inp_left | inp_right};
  wire [5:0] pressed = keys & ~keys_prev;
  wire move = pressed[0] || (hold == 15);

  reg [2:0] ser_clk;
  reg [1:0] ser_data, fast_sync;
  wire fast = fast_sync[1];
  always @(posedge clk) begin
    if (~rst_n) begin
      ser_clk   <= 0;
      ser_data  <= 0;
      fast_sync <= 0;
    end else begin
      ser_clk   <= {ser_clk[1:0], ui_in[0]};
      ser_data  <= {ser_data[0], ui_in[1]};
      fast_sync <= {fast_sync[0], ui_in[2]};
    end
  end

  always @(posedge clk) begin
    if (~rst_n) begin
      op_clear  <= 1;       // start with an empty drawing
      op_load   <= 0;
      op_paint  <= 0;
      op_serial <= 0;
      op_run    <= 0;
      paint     <= 0;
      cur_x     <= 0;
      cur_y     <= 0;
      example   <= 0;
      set_fault <= 0;
      view      <= NO_FILTER;
      keys_prev <= 0;
      hold      <= 0;
    end else begin
      if (last) begin
        op_run <= op_wait & ~op_run;
        if (op_run) begin
          {op_clear, op_load, op_paint, op_serial} <= 0;
          if (op_load) example <= (example == 9) ? 4'd0 : example + 4'd1;
          if (op_serial) begin
            cur_x <= (cur_x == 11) ? 4'd0 : cur_x + 4'd1;
            if (cur_x == 11) cur_y <= (cur_y == 11) ? 4'd0 : cur_y + 4'd1;
          end
        end
      end
      if (ser_clk[1] & ~ser_clk[2]) begin
        op_paint  <= 1;
        op_serial <= 1;
        paint     <= ser_data[1];
      end else if (frame_tick) begin
        keys_prev <= keys;
        hold      <= ~keys[0] ? 4'd0 : (hold == 15) ? 4'd11 : hold + 4'd1;
        if (inp_b) op_clear <= 1;
        else if (pressed[2]) op_load <= 1;
        else if (inp_a) begin
          op_paint <= 1;
          if (pressed[1]) paint <= ~cur_pixel;
        end
        if (pressed[5]) set_fault <= set_fault + 1;
        if (pressed[4]) view <= (view == 0) ? NO_FILTER : view - 5'd1;
        if (pressed[3]) view <= (view == NO_FILTER) ? 5'd0 : view + 5'd1;
        if (move) begin
          if (inp_up && cur_y != 0) cur_y <= cur_y - 1;
          if (inp_down && cur_y != 11) cur_y <= cur_y + 1;
          if (inp_left && cur_x != 0) cur_x <= cur_x - 1;
          if (inp_right && cur_x != 11) cur_x <= cur_x + 1;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // CNN
  // ---------------------------------------------------------------------------
  reg       go, busy;
  reg [4:0] f;              // filter
  reg [3:0] c;              // digit whose score is being computed
  wire [4:0] filter = busy ? f : view;

  // Clock 1: multiply 16 pixels (1 bit) by 16 weights (3 bits, two's complement) and add
  // up. That is counting: sum = ones + 2 * twos - 4 * fours
  reg [15:0] k_fours, k_twos, k_ones;   // weights of the filter, one bit plane each
  reg [2:0] threshold;
  wire [15:0] window = {ring[3][3:0], ring[2][3:0], ring[1][3:0], ring[0][3:0]};
  reg [5:0] plus;
  reg [4:0] fours;

  function [4:0] count(input [15:0] v);
    count = {4'b0, v[0]} + {4'b0, v[1]} + {4'b0, v[2]} + {4'b0, v[3]} + {4'b0, v[4]} + {4'b0, v[5]}
          + {4'b0, v[6]} + {4'b0, v[7]} + {4'b0, v[8]} + {4'b0, v[9]} + {4'b0, v[10]} + {4'b0, v[11]}
          + {4'b0, v[12]} + {4'b0, v[13]} + {4'b0, v[14]} + {4'b0, v[15]};
  endfunction

  // Clock 2: compare with the threshold, read the weight of (digit, filter, region)
  function [1:0] third(input [3:0] v);
    third = (v < 3) ? 2'd0 : (v < 6) ? 2'd1 : 2'd2;
  endfunction
  reg  valid, fires;
  reg  [1:0] region_y, region_x;
  wire enough = {1'b0, plus} >= {fours, 2'b0} + {4'b0, threshold};
  reg  [9:0] w_twos, w_ones;
  reg  [1:0] weight;

  // Broken weights: always the same ones, spread by a mix of the address bits
  wire [12:0] h = {c, f, region_y, region_x};
  wire [2:0] mix = {h[2] ^ h[5] ^ h[9] ^ h[11] ^ (h[0] & h[7]) ^ (h[4] & h[10]),
                    h[1] ^ h[6] ^ h[8] ^ h[12] ^ (h[3] & h[9]) ^ (h[5] & h[2]),
                    h[0] ^ h[3] ^ h[7] ^ h[10] ^ (h[1] & h[4]) ^ (h[6] & h[11])};
  wire broken = (set_fault != 0) && mix[0] && (set_fault == 3 || mix[1]) && (set_fault != 1 || mix[2]);

  // Clock 3: add the weight to the score
  reg [10:0] score, best;
  reg [3:0] winner, answer;
  reg       flip;
  reg [5:0] bias;
  wire [3:0] next_c = busy ? c + 4'd1 : 4'd0;
  // Signed compare, written as unsigned (flip the sign bits): every simulator agrees
  wire better = (c == 0) || ({~score[10], score[10-1:0]} > {~best[10], best[10-1:0]});
  wire class_done = busy && last && (f == LAST_FILTER);
  wire start = ~busy && last && go && (op_run || ~op_wait);

  always @(posedge clk) begin
    plus     <= {1'b0, count(window & k_ones)} + {count(window & k_twos), 1'b0};
    fours    <= count(window & k_fours);
    valid    <= (y < 9) && (x < 9);
    region_y <= third(y);
    region_x <= third(x);
    fires    <= valid && enough;
    weight   <= broken ? 2'd0 : {w_twos[c], w_ones[c]};
  end

  always @(posedge clk) begin
    if (~rst_n) begin
      go     <= 0;
      busy   <= 0;
      f      <= 0;
      c      <= 0;
      score  <= 0;
      best   <= 0;
      winner <= 0;
      answer <= NO_ANSWER;
      flip   <= 0;
    end else begin
      if (frame_tick | fast) go <= 1;
      else if (start) go <= 0;
      if (start) busy <= 1;
      if (busy && last) f <= class_done ? 5'd0 : f + 5'd1;
      if (class_done) begin
        c <= (c == 9) ? 4'd0 : next_c;
        if (better) begin
          best   <= score;
          winner <= c;
        end
        if (c == 9) begin
          busy   <= 0;
          flip   <= ~flip;
          answer <= ~not_empty ? NO_ANSWER : better ? c : winner;
        end
      end
      if (start || class_done) score <= {{5{bias[5]}}, bias};
      else if (fires && busy) score <= score + {{9{weight[1]}}, weight};
    end
  end

  assign uio_out = {3'b0, flip, answer};
  assign uio_oe  = 8'b0001_1111;

  // Score bars: a ring of 10 values. The CNN writes them, the display turns them.
  reg [3:0] bars[0:9];
  integer k;  // each always block needs its own loop variable
  wire [3:0] bar_new = score[10] ? 4'd0 : (score[10-1:2+4] != 0) ? 4'd15 : score[2+:4];
  always @(posedge clk) begin
    if (~rst_n) begin
      for (k = 0; k < 10; k = k + 1) bars[k] <= 0;
    end else if (class_done || (line_tick && pix_y[4:0] == 31 && show_row < 10)) begin
      for (k = 0; k < 9; k = k + 1) bars[k] <= bars[k+1];
      bars[9] <= class_done ? bar_new : bars[0];
    end
  end

  // Trained network -----------------------------------------------------------
  // Filters: bit planes of the 4x4 weights (bottom right first), and the threshold
  always @(*) begin
    case (filter)
      0: {k_fours, k_twos, k_ones, threshold} = {16'b0000000010000110, 16'b0000000011000111, 16'b1000100001000110, 3'd3};
      1: {k_fours, k_twos, k_ones, threshold} = {16'b0001000000001111, 16'b0001001000011000, 16'b1001010001100111, 3'd4};
      2: {k_fours, k_twos, k_ones, threshold} = {16'b0001011111101000, 16'b0001010101101000, 16'b1101001010100010, 3'd1};
      3: {k_fours, k_twos, k_ones, threshold} = {16'b1110000000101000, 16'b1110111100101000, 16'b1110001000101000, 3'd5};
      4: {k_fours, k_twos, k_ones, threshold} = {16'b0010011001101100, 16'b0010010000111000, 16'b1100111001000100, 3'd2};
      5: {k_fours, k_twos, k_ones, threshold} = {16'b0100100110011001, 16'b0100000101101000, 16'b0110100110011101, 3'd2};
      6: {k_fours, k_twos, k_ones, threshold} = {16'b0001000100010001, 16'b0001000100010001, 16'b0111010101100000, 3'd3};
      7: {k_fours, k_twos, k_ones, threshold} = {16'b1111000100000001, 16'b1001000100000001, 16'b0110000110110101, 3'd1};
      8: {k_fours, k_twos, k_ones, threshold} = {16'b0000001001100110, 16'b0000001001100110, 16'b1001100111010100, 3'd3};
      9: {k_fours, k_twos, k_ones, threshold} = {16'b0100010001000000, 16'b0000000000000000, 16'b1100110111010001, 3'd3};
      10: {k_fours, k_twos, k_ones, threshold} = {16'b1000100100111000, 16'b1001110110111000, 16'b1000101100111001, 3'd3};
      11: {k_fours, k_twos, k_ones, threshold} = {16'b0001011100000000, 16'b0001010100000000, 16'b1111111010001110, 3'd5};
      12: {k_fours, k_twos, k_ones, threshold} = {16'b1001000100111110, 16'b1001000000001000, 16'b0011100100110110, 3'd0};
      13: {k_fours, k_twos, k_ones, threshold} = {16'b0000111001110000, 16'b0000111001110100, 16'b1110101000011010, 3'd2};
      14: {k_fours, k_twos, k_ones, threshold} = {16'b0001100000100000, 16'b1001101100100000, 16'b0101100000100000, 3'd3};
      15: {k_fours, k_twos, k_ones, threshold} = {16'b0000110011100011, 16'b0000110010100010, 16'b0111110011001001, 3'd1};
      16: {k_fours, k_twos, k_ones, threshold} = {16'b0000111110010000, 16'b0000100010010000, 16'b0101011100010111, 3'd1};
      17: {k_fours, k_twos, k_ones, threshold} = {16'b1111000000001100, 16'b1100000000001100, 16'b0011101010000100, 3'd1};
      18: {k_fours, k_twos, k_ones, threshold} = {16'b1110011000110011, 16'b1110010000010011, 16'b1011011010110011, 3'd1};
      19: {k_fours, k_twos, k_ones, threshold} = {16'b0010100110011100, 16'b0010100110111100, 16'b0110111011011011, 3'd3};
      default: {k_fours, k_twos, k_ones, threshold} = {48'b0, 3'd1};  // never fires
    endcase
  end

  always @(*) begin
    case (next_c)
      0: bias = 6'b111010;  // -6
      1: bias = 6'b010111;  // 23
      2: bias = 6'b111001;  // -7
      3: bias = 6'b111100;  // -4
      4: bias = 6'b111011;  // -5
      5: bias = 6'b111000;  // -8
      6: bias = 6'b111100;  // -4
      7: bias = 6'b111111;  // -1
      8: bias = 6'b001001;  // 9
      9: bias = 6'b000010;  // 2
      default: bias = 6'd0;
    endcase
  end

  // Output weights: {filter, region row, region column}. Each bit plane has one bit per
  // digit, digit 9 first.
  always @(*) begin
    case ({f, region_y, region_x})
      {5'd0, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0010001001, 10'b0110011001};
      {5'd0, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0001100010, 10'b0001100010};
      {5'd0, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0001110010, 10'b1111111011};
      {5'd0, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0010001110, 10'b1110011110};
      {5'd0, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0000000010, 10'b0000000010};
      {5'd0, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0000000010, 10'b0001000011};
      {5'd0, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b1010001010, 10'b1111001011};
      {5'd0, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0010000010, 10'b0010000010};
      {5'd0, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0010000001, 10'b0010000001};
      {5'd1, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0001000000, 10'b0011000000};
      {5'd1, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0001010010, 10'b0001011011};
      {5'd1, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0001110010, 10'b1111110010};
      {5'd1, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b1101010000, 10'b1111010100};
      {5'd1, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b1000000011, 10'b1001000111};
      {5'd1, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b1100010011, 10'b1111110011};
      {5'd1, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0111010001, 10'b0111111001};
      {5'd1, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0111000010, 10'b1111111010};
      {5'd1, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b1110010010, 10'b1110010110};
      {5'd2, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0000000010, 10'b1000010011};
      {5'd2, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0100001100, 10'b0100001100};
      {5'd2, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b1000001101, 10'b1001101101};
      {5'd2, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b1001000000, 10'b1011000100};
      {5'd2, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0100000000, 10'b0110000100};
      {5'd2, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0000001001, 10'b0100001001};
      {5'd2, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0001000001, 10'b0011101111};
      {5'd2, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0101010000, 10'b0101110010};
      {5'd2, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0100100110, 10'b0101100111};
      {5'd3, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0000010000, 10'b0010010001};
      {5'd3, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0001010000, 10'b0001110000};
      {5'd3, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0000010110, 10'b0000110110};
      {5'd3, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0000001000, 10'b0000011100};
      {5'd3, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0010000011, 10'b1010010011};
      {5'd3, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0000100011, 10'b0000110011};
      {5'd3, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b1110000000, 10'b1110001101};
      {5'd3, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b1010010000, 10'b1010010000};
      {5'd3, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b1010000000, 10'b1010000000};
      {5'd4, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0000001010, 10'b0000001010};
      {5'd4, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b1110001100, 10'b1111011110};
      {5'd4, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b1000100001, 10'b1000111001};
      {5'd4, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0100000000, 10'b0100000000};
      {5'd4, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0100100000, 10'b0110100000};
      {5'd4, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0001100000, 10'b1001100100};
      {5'd4, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0001010001, 10'b0101010101};
      {5'd4, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0101000100, 10'b0111000100};
      {5'd4, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0000000110, 10'b0000000110};
      {5'd5, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0010101010, 10'b0011111010};
      {5'd5, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b1010101001, 10'b1011111001};
      {5'd5, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b1000100001, 10'b1000110001};
      {5'd5, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0100101110, 10'b0110111111};
      {5'd5, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0100001000, 10'b0110001000};
      {5'd5, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0001101010, 10'b0011111111};
      {5'd5, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b1000101000, 10'b1101101000};
      {5'd5, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0101000100, 10'b0101000100};
      {5'd5, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0000000110, 10'b0000000111};
      {5'd6, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0010001110, 10'b0011101110};
      {5'd6, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b1010001100, 10'b1010101110};
      {5'd6, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b1111100000, 10'b1111110010};
      {5'd6, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0000001000, 10'b0001001000};
      {5'd6, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0000000001, 10'b0001000001};
      {5'd6, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0100001000, 10'b1100011000};
      {5'd6, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b1010111000, 10'b1010111100};
      {5'd6, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b1000111000, 10'b1000111100};
      {5'd6, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0100000100, 10'b0110000100};
      {5'd7, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b1101010011, 10'b1111010111};
      {5'd7, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0100010000, 10'b0111110101};
      {5'd7, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b1110011110, 10'b1111111110};
      {5'd7, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0101000011, 10'b0101110011};
      {5'd7, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0101000101, 10'b1101011101};
      {5'd7, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0001001000, 10'b0101011000};
      {5'd7, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0000000000, 10'b0001000000};
      {5'd7, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0100000000, 10'b0101000101};
      {5'd8, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0000001100, 10'b0000101100};
      {5'd8, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0000000000, 10'b0000010010};
      {5'd8, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0001100000, 10'b0011110010};
      {5'd8, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0010001000, 10'b0010001000};
      {5'd8, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0000001000, 10'b0000001000};
      {5'd8, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0101001000, 10'b0101001001};
      {5'd8, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b1000010000, 10'b1101010101};
      {5'd8, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b1000010000, 10'b1000010001};
      {5'd8, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0010010100, 10'b0010010100};
      {5'd9, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0000001000, 10'b0100101000};
      {5'd9, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0000101000, 10'b0000101101};
      {5'd9, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0001100000, 10'b0001101001};
      {5'd9, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0100000100, 10'b0100000101};
      {5'd9, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b1101001000, 10'b1111101011};
      {5'd9, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0100000000, 10'b1100000000};
      {5'd9, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b1000101000, 10'b1100101001};
      {5'd9, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0001001101, 10'b1011011111};
      {5'd9, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0000000101, 10'b0000000101};
      {5'd10, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0010110010, 10'b1110110011};
      {5'd10, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0000010110, 10'b0000010110};
      {5'd10, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0000000100, 10'b0000000100};
      {5'd10, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b1000101000, 10'b1100101100};
      {5'd10, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0000110011, 10'b0000110011};
      {5'd10, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0000100010, 10'b0000100010};
      {5'd10, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0001000000, 10'b0001000100};
      {5'd10, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0010010010, 10'b0010111011};
      {5'd10, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b1010010010, 10'b1110011011};
      {5'd11, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b1110000000, 10'b1110001000};
      {5'd11, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0101110001, 10'b0101111001};
      {5'd11, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0001100010, 10'b1111101111};
      {5'd11, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b1000000000, 10'b1000000010};
      {5'd11, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0001000001, 10'b0011000011};
      {5'd11, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0101100100, 10'b1101100101};
      {5'd11, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0000000100, 10'b0000010110};
      {5'd11, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0101000101, 10'b1101011111};
      {5'd11, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0011000101, 10'b1011011101};
      {5'd12, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0010001000, 10'b0011011000};
      {5'd12, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b1010001101, 10'b1010011101};
      {5'd12, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0000000000, 10'b0000001000};
      {5'd12, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b1100010000, 10'b1100011000};
      {5'd12, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0000000000, 10'b1000000000};
      {5'd12, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0001000001, 10'b0001000001};
      {5'd12, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0101010000, 10'b0101010000};
      {5'd12, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0000010000, 10'b0000010001};
      {5'd13, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b1001110011, 10'b1011111011};
      {5'd13, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0001010010, 10'b1111010110};
      {5'd13, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0000011010, 10'b0000111010};
      {5'd13, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0001000001, 10'b0001000001};
      {5'd13, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0000000011, 10'b0000000011};
      {5'd13, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b1000000010, 10'b1000100010};
      {5'd13, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0010000110, 10'b0010000110};
      {5'd13, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0010000010, 10'b0010000010};
      {5'd13, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b1010101000, 10'b1010101100};
      {5'd14, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b0000001100, 10'b0000001100};
      {5'd14, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0000010010, 10'b0010010010};
      {5'd14, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0110001010, 10'b0110011010};
      {5'd14, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0010000011, 10'b0010000011};
      {5'd14, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0000000011, 10'b0000000011};
      {5'd14, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b1010010000, 10'b1111111101};
      {5'd14, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b1010010010, 10'b1010010110};
      {5'd14, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0010100000, 10'b0010100110};
      {5'd15, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b1000100010, 10'b1010100010};
      {5'd15, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0101000000, 10'b0111010000};
      {5'd15, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0000100000, 10'b0000100000};
      {5'd15, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0001000001, 10'b0001001001};
      {5'd15, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b1000000000, 10'b1000000000};
      {5'd15, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b1110010010, 10'b1111010010};
      {5'd15, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0111010101, 10'b0111111101};
      {5'd15, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0110010100, 10'b0110111101};
      {5'd15, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b1010010000, 10'b1010111110};
      {5'd16, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b1101100010, 10'b1111101110};
      {5'd16, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0000010011, 10'b1000010011};
      {5'd16, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0000011111, 10'b0001111111};
      {5'd16, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b1101000001, 10'b1111100101};
      {5'd16, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0100000010, 10'b0100000010};
      {5'd16, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b1000010010, 10'b1001110010};
      {5'd16, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0101000000, 10'b0101000000};
      {5'd16, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0010000000, 10'b0011000100};
      {5'd16, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b1100101000, 10'b1100101110};
      {5'd17, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b1001110001, 10'b1011111001};
      {5'd17, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0000010001, 10'b0000010001};
      {5'd17, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0011011010, 10'b0011111011};
      {5'd17, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0101000111, 10'b1101011111};
      {5'd17, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0010000111, 10'b1010000111};
      {5'd17, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b1000001010, 10'b1000101110};
      {5'd17, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0011000100, 10'b1011101100};
      {5'd17, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0010010000, 10'b0111010000};
      {5'd17, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0010101000, 10'b0010101110};
      {5'd18, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b1100100001, 10'b1100111111};
      {5'd18, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0000100000, 10'b1000100100};
      {5'd18, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0001000001, 10'b0001000001};
      {5'd18, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0111000100, 10'b0111101101};
      {5'd18, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0010010000, 10'b0010110000};
      {5'd18, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0000000010, 10'b0000000010};
      {5'd18, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b0000000100, 10'b0010000110};
      {5'd18, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0000000001, 10'b0000000001};
      {5'd19, 2'd0, 2'd0}: {w_twos, w_ones} = {10'b1000001101, 10'b1101011101};
      {5'd19, 2'd0, 2'd1}: {w_twos, w_ones} = {10'b0001100000, 10'b0001100100};
      {5'd19, 2'd0, 2'd2}: {w_twos, w_ones} = {10'b0001110010, 10'b1101110111};
      {5'd19, 2'd1, 2'd0}: {w_twos, w_ones} = {10'b0010001110, 10'b1110101111};
      {5'd19, 2'd1, 2'd1}: {w_twos, w_ones} = {10'b0010000100, 10'b0110000100};
      {5'd19, 2'd1, 2'd2}: {w_twos, w_ones} = {10'b0000000110, 10'b0001100111};
      {5'd19, 2'd2, 2'd0}: {w_twos, w_ones} = {10'b0010000110, 10'b0011001111};
      {5'd19, 2'd2, 2'd1}: {w_twos, w_ones} = {10'b1000000100, 10'b1001000100};
      {5'd19, 2'd2, 2'd2}: {w_twos, w_ones} = {10'b0001100001, 10'b0101110001};
      default: {w_twos, w_ones} = 20'd0;
    endcase
  end

  // ---------------------------------------------------------------------------
  // 5x7 font: labels, the answer, and the example digits
  // ---------------------------------------------------------------------------
  wire in_answer = (pix_x[9:7] == 4) && (pix_x[6:4] < 5) && (pix_y >= 336) && (pix_y < 448);
  wire [2:0] answer_row = pix_y[6:4] - 3'd5;
  wire loading = op_run & op_load;

  // Stretch 5x7 to 7x10 for the example digits (7 = empty)
  reg [2:0] load_row, load_col;
  always @(*) begin
    case (y)
      1: load_row = 0;
      2, 3: load_row = 1;
      4: load_row = 2;
      5: load_row = 3;
      6, 7: load_row = 4;
      8, 9: load_row = 5;
      10: load_row = 6;
      default: load_row = 7;
    endcase
    case (x)
      3: load_col = 0;
      4, 5: load_col = 1;
      6: load_col = 2;
      7, 8: load_col = 3;
      9: load_col = 4;
      default: load_col = 7;
    endcase
  end

  wire [3:0] font_char = loading ? example : in_answer ? answer : (show_row == 12) ? 4'd11 : pix_y[8:5];
  wire [2:0] font_row = loading ? load_row : in_answer ? answer_row : pix_y[4:2];
  wire [2:0] font_col = loading ? load_col : in_answer ? pix_x[6:4] : pix_x[4:2];

  reg [4:0] font;
  always @(*) begin
    case ({font_char, font_row})
      {4'd0, 3'd0}: font = 5'b01110;
      {4'd0, 3'd1}: font = 5'b10001;
      {4'd0, 3'd2}: font = 5'b10001;
      {4'd0, 3'd3}: font = 5'b10001;
      {4'd0, 3'd4}: font = 5'b10001;
      {4'd0, 3'd5}: font = 5'b10001;
      {4'd0, 3'd6}: font = 5'b01110;
      {4'd1, 3'd0}: font = 5'b00100;
      {4'd1, 3'd1}: font = 5'b01100;
      {4'd1, 3'd2}: font = 5'b00100;
      {4'd1, 3'd3}: font = 5'b00100;
      {4'd1, 3'd4}: font = 5'b00100;
      {4'd1, 3'd5}: font = 5'b00100;
      {4'd1, 3'd6}: font = 5'b01110;
      {4'd2, 3'd0}: font = 5'b01110;
      {4'd2, 3'd1}: font = 5'b10001;
      {4'd2, 3'd2}: font = 5'b00001;
      {4'd2, 3'd3}: font = 5'b00010;
      {4'd2, 3'd4}: font = 5'b00100;
      {4'd2, 3'd5}: font = 5'b01000;
      {4'd2, 3'd6}: font = 5'b11111;
      {4'd3, 3'd0}: font = 5'b11111;
      {4'd3, 3'd1}: font = 5'b00010;
      {4'd3, 3'd2}: font = 5'b00100;
      {4'd3, 3'd3}: font = 5'b00010;
      {4'd3, 3'd4}: font = 5'b00001;
      {4'd3, 3'd5}: font = 5'b10001;
      {4'd3, 3'd6}: font = 5'b01110;
      {4'd4, 3'd0}: font = 5'b00010;
      {4'd4, 3'd1}: font = 5'b00110;
      {4'd4, 3'd2}: font = 5'b01010;
      {4'd4, 3'd3}: font = 5'b10010;
      {4'd4, 3'd4}: font = 5'b11111;
      {4'd4, 3'd5}: font = 5'b00010;
      {4'd4, 3'd6}: font = 5'b00010;
      {4'd5, 3'd0}: font = 5'b11111;
      {4'd5, 3'd1}: font = 5'b10000;
      {4'd5, 3'd2}: font = 5'b11110;
      {4'd5, 3'd3}: font = 5'b00001;
      {4'd5, 3'd4}: font = 5'b00001;
      {4'd5, 3'd5}: font = 5'b10001;
      {4'd5, 3'd6}: font = 5'b01110;
      {4'd6, 3'd0}: font = 5'b00110;
      {4'd6, 3'd1}: font = 5'b01000;
      {4'd6, 3'd2}: font = 5'b10000;
      {4'd6, 3'd3}: font = 5'b11110;
      {4'd6, 3'd4}: font = 5'b10001;
      {4'd6, 3'd5}: font = 5'b10001;
      {4'd6, 3'd6}: font = 5'b01110;
      {4'd7, 3'd0}: font = 5'b11111;
      {4'd7, 3'd1}: font = 5'b00001;
      {4'd7, 3'd2}: font = 5'b00010;
      {4'd7, 3'd3}: font = 5'b00100;
      {4'd7, 3'd4}: font = 5'b01000;
      {4'd7, 3'd5}: font = 5'b01000;
      {4'd7, 3'd6}: font = 5'b01000;
      {4'd8, 3'd0}: font = 5'b01110;
      {4'd8, 3'd1}: font = 5'b10001;
      {4'd8, 3'd2}: font = 5'b10001;
      {4'd8, 3'd3}: font = 5'b01110;
      {4'd8, 3'd4}: font = 5'b10001;
      {4'd8, 3'd5}: font = 5'b10001;
      {4'd8, 3'd6}: font = 5'b01110;
      {4'd9, 3'd0}: font = 5'b01110;
      {4'd9, 3'd1}: font = 5'b10001;
      {4'd9, 3'd2}: font = 5'b10001;
      {4'd9, 3'd3}: font = 5'b01111;
      {4'd9, 3'd4}: font = 5'b00001;
      {4'd9, 3'd5}: font = 5'b00010;
      {4'd9, 3'd6}: font = 5'b01100;
      {4'd11, 3'd0}: font = 5'b11111;
      {4'd11, 3'd1}: font = 5'b10000;
      {4'd11, 3'd2}: font = 5'b10000;
      {4'd11, 3'd3}: font = 5'b11110;
      {4'd11, 3'd4}: font = 5'b10000;
      {4'd11, 3'd5}: font = 5'b10000;
      {4'd11, 3'd6}: font = 5'b10000;
      default: font = 5'b00000;
    endcase
  end
  wire [7:0] font_bits = {font, 3'b0};
  assign font_dot = font_bits[~font_col];

  // ---------------------------------------------------------------------------
  // Display
  // ---------------------------------------------------------------------------
  localparam [5:0] BLACK  = 6'b00_00_00;
  localparam [5:0] GRAY   = 6'b01_01_01;
  localparam [5:0] WHITE  = 6'b11_11_11;
  localparam [5:0] RED    = 6'b11_00_00;
  localparam [5:0] GREEN  = 6'b00_11_00;
  localparam [5:0] CYAN   = 6'b00_11_11;
  localparam [5:0] YELLOW = 6'b11_11_00;
  localparam [5:0] ORANGE = 6'b11_10_00;

  // Pick the row that is shown next out of the ring: the pixels, and where the filter
  // fires. "fires" is 2 clocks late, and is shown one cell down and right, which is
  // close to the middle of the 4x4 window.
  reg [11:0] row_pixels, row_fires;
  always @(posedge clk) begin
    if (~rst_n) show_row <= 0;
    else if (line_tick && pix_y[4:0] == 31) show_row <= show_row + 1;
    if (y == show_row) row_pixels[x] <= pixel;
    if (y == show_row + 4'd1 && x < 11) row_fires[x+4'd1] <= fires;
    row_fires[0] <= 0;
  end

  wire [3:0] col = pix_x[8:5];
  wire in_grid = (pix_x < 384) && (pix_y < 384);               // 32x32 pixels per cell
  wire cell_line = (pix_x[4:0] == 0) || (pix_y[4:0] == 0);
  wire cell_edge = (pix_x[4:2] == 0) || (pix_x[4:2] == 7) || (pix_y[4:2] == 0) || (pix_y[4:2] == 7);
  wire cell_mid = (pix_x[4:3] == 1 || pix_x[4:3] == 2) && (pix_y[4:3] == 1 || pix_y[4:3] == 2);
  wire here = (col == cur_x) && (pix_y[8:5] == cur_y);
  wire bar_line = (pix_y[4:3] == 1) || (pix_y[4:3] == 2);
  wire in_rows = (pix_y < 320);
  wire in_label = in_rows && (pix_x[9:5] == 13);               // x = 416..447
  wire in_bar = in_rows && (pix_x[9:6] >= 7);                  // x = 448..575, 8 pixels per unit
  wire [7:0] bar_x = pix_x[7:0] - 8'd192;
  wire is_answer = (answer == pix_y[8:5]);
  wire in_fault = (pix_y[8:5] == 12) && (pix_x < 160);         // "F" and 4 positions

  reg [5:0] color;
  always @(*) begin
    color = BLACK;
    if (in_grid) begin
      if (here && cell_edge) color = YELLOW;
      else if (row_fires[col] && cell_mid) color = ORANGE;
      else if (row_pixels[col]) color = WHITE;
      else if (cell_line) color = GRAY;
    end else if (in_label) begin
      if (font_dot) color = is_answer ? GREEN : WHITE;
    end else if (in_bar) begin
      if (bar_line && ~bar_x[7] && bars[0] > bar_x[6:3]) color = is_answer ? GREEN : CYAN;
    end else if (in_answer) begin
      if (font_dot) color = GREEN;
    end else if (in_fault) begin
      if (pix_x[7:5] == 0) begin
        if (font_dot) color = WHITE;
      end else if (bar_line && pix_x[4:2] != 0) color = (pix_x[6:5] - 2'd1 == set_fault) ? RED : GRAY;
    end
  end

  always @(posedge clk) begin
    if (~rst_n) {R, G, B} <= 0;
    else {R, G, B} <= video_active ? color : BLACK;
  end

  // Suppress unused signals warning
  wire _unused_ok = &{ena, ui_in[7], ui_in[3], uio_in, inp_present, inp_x, inp_y, bar_x[2:0]};

endmodule

`default_nettype wire
