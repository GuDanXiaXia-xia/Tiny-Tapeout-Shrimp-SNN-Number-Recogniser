/*
 * Copyright (c) 2026 Zhehai Chen
 * VGA and gamepad example code: Copyright (c) 2025 Uri Shaked
 * SPDX-License-Identifier: Apache-2.0
 *
 * SPIKING DIGIT RECOGNISER v3 - draw a digit on an 8x8 grid. 20 hidden and
 * 10 output leaky integrate-and-fire (LIF) neurons decide which digit it is.
 *
 * How to use (VGA Playground):
 *   1. Click the gamepad icon (top right), then click on the screen.
 *   2. Arrow keys = move, A = draw or erase (hold A and move to draw a line),
 *      B = clear, T (Start) = load the next example digit.
 *   3. L / R = output threshold down / up, Y / X = leak down / up,
 *      S (Select) = synapse faults: none, 1/8, 1/4, 1/2.
 *
 * Screen: left = drawing; the strip below it = the 20 hidden neurons (orange =
 * fired in the last step). Right = one row per output neuron 0-9: membrane
 * potential (bar, with the threshold line) and spike count (blocks). Below = the
 * settings T (threshold), L (leak), F (faults), and the answer.
 *
 * How it works: time runs in steps of 2 frames. Every lit pixel spikes on every
 * second step (neighbouring pixels take turns). In each step, each neuron does
 *     v = v - v*leak + sum(weights of the inputs that spiked),  never below 0
 *     if v >= threshold: fire one spike, v = v - threshold
 * first for the 20 hidden neurons (inputs = pixels), then for the 10 output
 * neurons (inputs = hidden neurons). After 16 steps the output neuron with the
 * most spikes wins, and a new window starts. Weights are -3 to 3.
 * A synapse fault drops one spike at one synapse, chosen at random every time.
 *
 * Without a screen: shift in 70 bits on ui[1], one per rising edge of ui[0]:
 * threshold (2 bits), leak (2), faults (2), then the 64 pixels, all MSB / top left
 * first. uio[3:0] is the answer (10 = none) and uio[4] flips at every new answer.
 * Wait for two flips after the last bit. ui[2] = 1 runs at full speed (the neuron
 * bars on the screen are then not valid).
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

  localparam [3:0] NO_ANSWER = 10;  // drawn as "?"
  localparam [4:0] LAST_HIDDEN = 19;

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

  // ---------------------------------------------------------------------------
  // Drawing: 8 rows of 8 pixels. Bit 7 of a row is the leftmost pixel.
  // ---------------------------------------------------------------------------
  reg [7:0] image[0:7];
  reg [2:0] cur_x, cur_y;   // cursor
  reg       paint;          // value that A draws while it is held
  reg [3:0] example;        // next example digit for Start
  reg       loading;
  reg [2:0] load_row;
  reg [10:0] keys_prev;

  // Settings, each 0..3
  reg [1:0] set_threshold;  // output layer 4, 6, 8, 10 (hidden layer: always 8)
  reg [1:0] set_leak;       // 1/32, 1/16, 1/8, 1/4
  reg [1:0] set_fault;      // none, 1/8, 1/4, 1/2

  wire [10:0] keys = {inp_select, inp_l, inp_r, inp_y, inp_x,
                      inp_up, inp_down, inp_left, inp_right, inp_a, inp_start};
  wire [10:0] pressed = keys & ~keys_prev;
  wire frame_tick = (pix_x == 0) && (pix_y == 480);  // once per frame, after drawing

  wire [7:0] cur_mask = 8'b1000_0000 >> cur_x;
  wire [7:0] cur_row = image[cur_y];
  wire cur_pixel = (cur_row & cur_mask) != 0;
  wire paint_now = pressed[1] ? ~cur_pixel : paint;
  wire [4:0] font_bits;

  // Serial input, synchronised to clk
  reg [2:0] ser_clk;
  reg [1:0] ser_data, fast_sync;
  wire ser_shift = ser_clk[1] & ~ser_clk[2];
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

  integer i;  // loop variable of this always block only
  always @(posedge clk) begin
    if (~rst_n) begin
      for (i = 0; i < 8; i = i + 1) image[i] <= 0;
      cur_x     <= 3;
      cur_y     <= 3;
      paint     <= 0;
      example   <= 0;
      loading   <= 0;
      load_row  <= 0;
      keys_prev <= 0;
      set_threshold <= 2;
      set_leak      <= 2;
      set_fault     <= 0;
    end else if (ser_shift) begin
      // Settings and drawing form one long shift register
      {set_threshold, set_leak, set_fault} <= {set_threshold[0], set_leak, set_fault, image[0][7]};
      for (i = 0; i < 7; i = i + 1) image[i] <= {image[i][6:0], image[i+1][7]};
      image[7] <= {image[7][6:0], ser_data[1]};
    end else if (loading) begin
      // Copy one row of the example digit per clock (5x7 font in columns 1-5, rows 0-6)
      image[load_row] <= {1'b0, font_bits, 2'b0};
      load_row <= load_row + 1;
      if (load_row == 7) begin
        loading <= 0;
        example <= (example == 9) ? 0 : example + 1;
      end
    end else if (frame_tick) begin
      keys_prev <= keys;
      if (inp_b) begin
        for (i = 0; i < 8; i = i + 1) image[i] <= 0;
      end else if (pressed[0]) begin
        loading  <= 1;
        load_row <= 0;
      end else if (inp_a) begin
        paint <= paint_now;
        image[cur_y] <= paint_now ? (cur_row | cur_mask) : (cur_row & ~cur_mask);
      end
      if (pressed[10]) set_fault <= set_fault + 1;
      if (pressed[9] && set_threshold != 0) set_threshold <= set_threshold - 1;
      if (pressed[8] && set_threshold != 3) set_threshold <= set_threshold + 1;
      if (pressed[7] && set_leak != 0) set_leak <= set_leak - 1;
      if (pressed[6] && set_leak != 3) set_leak <= set_leak + 1;
      if (pressed[5] && cur_y != 0) cur_y <= cur_y - 1;
      if (pressed[4] && cur_y != 7) cur_y <= cur_y + 1;
      if (pressed[3] && cur_x != 0) cur_x <= cur_x - 1;
      if (pressed[2] && cur_x != 7) cur_x <= cur_x + 1;
    end
  end

  // ---------------------------------------------------------------------------
  // Spiking network: one shared adder. In each step it visits
  //   20 hidden neurons x 64 pixel synapses, then 10 output neurons x 20 hidden synapses
  // ---------------------------------------------------------------------------
  reg [2:0] hidden_v[0:LAST_HIDDEN];  // hidden membrane potentials (0..7), a ring: the neuron being updated is at [0]
  reg [LAST_HIDDEN:0] hidden_fired;   // hidden neurons that fired in this step
  reg [4:0] potential[0:9];     // output membrane potentials 0..31 (cleared by "first_step")
  reg [3:0] spikes[0:9];        // output spikes in this window
  reg [9:0] fired;              // which output neurons fired in the last step
  reg       half;               // a step starts on every second frame (or at once if fast)
  reg [3:0] step;               // 0..15
  reg       run, update, write;
  reg       layer;              // 0 = hidden, 1 = output
  reg [4:0] neuron;             // neuron of this layer
  reg [5:0] syn;                // synapse: pixel {y, x} or hidden neuron
  reg signed [7:0] current;     // summed input current
  reg [8:0] best;               // best {spikes, potential} so far
  reg [3:0] winner, answer;
  reg       any_fired, click, flip;

  // The output memories have one read port: the network uses it while running,
  // the display uses it the rest of the time
  wire [3:0] mem_addr = run ? neuron[3:0] : pix_y[8:5];
  wire [4:0] mem_potential = potential[mem_addr];
  wire [3:0] mem_spikes = spikes[mem_addr];
  wire [2:0] mem_hidden = hidden_v[0];

  // Does this input spike in this step?
  wire [7:0] syn_row = image[syn[5:3]];
  wire pixel_spike = ((syn_row & (8'b1000_0000 >> syn[2:0])) != 0) && ((syn[3] ^ syn[0]) == step[0]);
  wire input_spike = layer ? hidden_fired[syn[4:0]] : pixel_spike;
  wire syn_done = layer ? (syn[4:0] == LAST_HIDDEN) : (syn == 63);
  wire layer_done = layer ? (neuron == 9) : (neuron == LAST_HIDDEN);

  // Synapse faults: pseudo-random bits (16-bit LFSR), a new draw for every synapse
  reg [15:0] lfsr;
  always @(posedge clk) begin
    if (~rst_n) lfsr <= 1;
    else lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
  end
  wire fault = (set_fault != 0) && lfsr[0] && (set_fault == 3 || lfsr[5]) && (set_fault != 1 || lfsr[11]);

  // Weight of this synapse (-3 to 3), from the tables at the end of the network
  reg [2:0] w_hidden, w_output;
  wire [2:0] weight = layer ? w_output : w_hidden;

  // Leaky integrate-and-fire, split over three clocks to keep each path short:
  //   1. read the memory and leak (ready long before "update")
  //   2. "update": add the current, compare with the threshold
  //   3. "write":  store the result and keep the best neuron so far
  reg [6:0] v_leak, v_new;
  reg [3:0] s_old, s_new;
  reg       fire;
  wire [2:0] th_half = {1'b0, set_threshold} + 3'd2;
  wire [3:0] out_threshold = {th_half, 1'b0};  // 2 * (set + 2)
  wire [8:0] threshold = layer ? {5'b0, out_threshold} : 9'd8;
  wire first_step = (step == 0);
  wire [6:0] v_old = first_step ? 7'd0 : layer ? {2'b0, mem_potential} : {4'b0, mem_hidden};
  reg [4:0] leak;
  always @(*) begin
    case (set_leak)
      0: leak = {3'b0, v_old[6:5]};
      1: leak = {2'b0, v_old[6:4]};
      2: leak = {1'b0, v_old[6:3]};
      default: leak = v_old[6:2];
    endcase
  end
  wire [8:0] v_sum = {2'b0, v_leak} + {current[7], current};
  wire [8:0] v_pos = v_sum[8] ? 9'd0 : v_sum;
  wire over = (v_pos >= threshold);
  wire [8:0] v_after = over ? v_pos - threshold : v_pos;
  wire [6:0] v_max = layer ? 7'd31 : 7'd7;
  // Signed compare written unsigned: every simulator agrees
  wire better = (neuron == 0) || ({s_new, v_new[4:0]} > best);

  always @(posedge clk) begin
    v_leak <= v_old - {2'b0, leak};
    s_old  <= first_step ? 4'd0 : mem_spikes;
    v_new  <= (v_after > {2'b0, v_max}) ? v_max : v_after[6:0];
    s_new  <= (over && s_old != 15) ? s_old + 1 : s_old;
    fire   <= over;
  end

  integer h;  // loop variable of this always block only
  always @(posedge clk) begin
    if (~rst_n) begin
      hidden_fired <= 0;
      fired     <= 0;
      half      <= 0;
      step      <= 0;
      run       <= 0;
      update    <= 0;
      write     <= 0;
      layer     <= 0;
      neuron    <= 0;
      syn       <= 0;
      current   <= 0;
      best      <= 0;
      winner    <= 0;
      answer    <= NO_ANSWER;
      any_fired <= 0;
      click     <= 0;
      flip      <= 0;
    end else if (~run) begin
      if (pix_x == 0 && pix_y == 481) half <= ~half;
      run <= fast || (half && pix_x == 0 && pix_y == 481);
    end else if (~update) begin
      // Add up the weights of the inputs that spiked
      if (input_spike && ~fault) current <= current + {{5{weight[2]}}, weight};
      if (syn_done) begin
        syn    <= 0;
        update <= 1;
      end else syn <= syn + 1;
    end else if (~write) begin
      write <= 1;
    end else begin
      // Update one neuron
      current <= 0;
      update  <= 0;
      write   <= 0;
      if (~layer) begin
        for (h = 0; h < LAST_HIDDEN; h = h + 1) hidden_v[h] <= hidden_v[h+1];
        hidden_v[LAST_HIDDEN] <= v_new[2:0];
        hidden_fired <= {fire, hidden_fired[LAST_HIDDEN:1]};  // after all updates, bit n = neuron n
      end else begin
        potential[neuron[3:0]] <= v_new[4:0];
        spikes[neuron[3:0]]    <= s_new;
        fired     <= {fire, fired[9:1]};  // after 10 updates, bit n belongs to neuron n
        any_fired <= any_fired | fire;
        if (better) begin
          best   <= {s_new, v_new[4:0]};
          winner <= neuron[3:0];
        end
      end
      if (~layer_done) neuron <= neuron + 1;
      else if (~layer) begin
        neuron <= 0;
        layer  <= 1;
      end else begin
        neuron    <= 0;
        layer     <= 0;
        run       <= 0;
        step      <= step + 1;
        any_fired <= 0;
        if (any_fired | fire) click <= ~click;
        if (step == 15) begin
          flip <= ~flip;
          if (better) answer <= (s_new == 0) ? NO_ANSWER : neuron[3:0];
          else answer <= (best[8:5] == 0) ? NO_ANSWER : winner;
        end
      end
    end
  end

  // Sound: one click on uio[7] for every step in which an output neuron fires
  // Answer on uio[3:0], and uio[4] flips whenever a new answer is ready
  assign uio_out = {click, 2'b0, flip, answer};
  assign uio_oe  = 8'b1001_1111;

  // Trained weights: {hidden neuron, pixel} and {output neuron, hidden neuron}; others are 0
  always @(*) begin
    case ({neuron[4:0], syn})
      {5'd0, 6'd0}: w_hidden = 3'b010;
      {5'd0, 6'd1}: w_hidden = 3'b010;
      {5'd0, 6'd2}: w_hidden = 3'b001;
      {5'd0, 6'd3}: w_hidden = 3'b011;
      {5'd0, 6'd4}: w_hidden = 3'b010;
      {5'd0, 6'd5}: w_hidden = 3'b001;
      {5'd0, 6'd7}: w_hidden = 3'b111;
      {5'd0, 6'd8}: w_hidden = 3'b110;
      {5'd0, 6'd9}: w_hidden = 3'b110;
      {5'd0, 6'd12}: w_hidden = 3'b011;
      {5'd0, 6'd13}: w_hidden = 3'b011;
      {5'd0, 6'd14}: w_hidden = 3'b001;
      {5'd0, 6'd16}: w_hidden = 3'b101;
      {5'd0, 6'd17}: w_hidden = 3'b101;
      {5'd0, 6'd18}: w_hidden = 3'b101;
      {5'd0, 6'd19}: w_hidden = 3'b101;
      {5'd0, 6'd20}: w_hidden = 3'b110;
      {5'd0, 6'd21}: w_hidden = 3'b010;
      {5'd0, 6'd22}: w_hidden = 3'b011;
      {5'd0, 6'd23}: w_hidden = 3'b001;
      {5'd0, 6'd24}: w_hidden = 3'b111;
      {5'd0, 6'd25}: w_hidden = 3'b111;
      {5'd0, 6'd27}: w_hidden = 3'b111;
      {5'd0, 6'd28}: w_hidden = 3'b110;
      {5'd0, 6'd29}: w_hidden = 3'b111;
      {5'd0, 6'd30}: w_hidden = 3'b001;
      {5'd0, 6'd31}: w_hidden = 3'b001;
      {5'd0, 6'd32}: w_hidden = 3'b001;
      {5'd0, 6'd33}: w_hidden = 3'b001;
      {5'd0, 6'd35}: w_hidden = 3'b111;
      {5'd0, 6'd36}: w_hidden = 3'b111;
      {5'd0, 6'd38}: w_hidden = 3'b001;
      {5'd0, 6'd40}: w_hidden = 3'b010;
      {5'd0, 6'd41}: w_hidden = 3'b001;
      {5'd0, 6'd44}: w_hidden = 3'b001;
      {5'd0, 6'd46}: w_hidden = 3'b111;
      {5'd0, 6'd49}: w_hidden = 3'b001;
      {5'd0, 6'd51}: w_hidden = 3'b001;
      {5'd0, 6'd57}: w_hidden = 3'b001;
      {5'd0, 6'd58}: w_hidden = 3'b001;
      {5'd0, 6'd61}: w_hidden = 3'b111;
      {5'd0, 6'd62}: w_hidden = 3'b111;
      {5'd0, 6'd63}: w_hidden = 3'b001;
      {5'd1, 6'd0}: w_hidden = 3'b010;
      {5'd1, 6'd1}: w_hidden = 3'b001;
      {5'd1, 6'd2}: w_hidden = 3'b001;
      {5'd1, 6'd4}: w_hidden = 3'b001;
      {5'd1, 6'd5}: w_hidden = 3'b010;
      {5'd1, 6'd6}: w_hidden = 3'b011;
      {5'd1, 6'd7}: w_hidden = 3'b010;
      {5'd1, 6'd8}: w_hidden = 3'b111;
      {5'd1, 6'd10}: w_hidden = 3'b001;
      {5'd1, 6'd11}: w_hidden = 3'b010;
      {5'd1, 6'd12}: w_hidden = 3'b011;
      {5'd1, 6'd13}: w_hidden = 3'b010;
      {5'd1, 6'd14}: w_hidden = 3'b010;
      {5'd1, 6'd15}: w_hidden = 3'b001;
      {5'd1, 6'd17}: w_hidden = 3'b001;
      {5'd1, 6'd18}: w_hidden = 3'b010;
      {5'd1, 6'd19}: w_hidden = 3'b001;
      {5'd1, 6'd20}: w_hidden = 3'b101;
      {5'd1, 6'd21}: w_hidden = 3'b101;
      {5'd1, 6'd22}: w_hidden = 3'b101;
      {5'd1, 6'd23}: w_hidden = 3'b101;
      {5'd1, 6'd24}: w_hidden = 3'b001;
      {5'd1, 6'd25}: w_hidden = 3'b001;
      {5'd1, 6'd26}: w_hidden = 3'b001;
      {5'd1, 6'd28}: w_hidden = 3'b110;
      {5'd1, 6'd29}: w_hidden = 3'b111;
      {5'd1, 6'd30}: w_hidden = 3'b110;
      {5'd1, 6'd31}: w_hidden = 3'b101;
      {5'd1, 6'd32}: w_hidden = 3'b110;
      {5'd1, 6'd33}: w_hidden = 3'b111;
      {5'd1, 6'd35}: w_hidden = 3'b110;
      {5'd1, 6'd36}: w_hidden = 3'b111;
      {5'd1, 6'd37}: w_hidden = 3'b001;
      {5'd1, 6'd38}: w_hidden = 3'b001;
      {5'd1, 6'd40}: w_hidden = 3'b001;
      {5'd1, 6'd41}: w_hidden = 3'b111;
      {5'd1, 6'd43}: w_hidden = 3'b111;
      {5'd1, 6'd47}: w_hidden = 3'b001;
      {5'd1, 6'd48}: w_hidden = 3'b111;
      {5'd1, 6'd49}: w_hidden = 3'b111;
      {5'd1, 6'd50}: w_hidden = 3'b111;
      {5'd1, 6'd51}: w_hidden = 3'b001;
      {5'd1, 6'd55}: w_hidden = 3'b001;
      {5'd1, 6'd61}: w_hidden = 3'b111;
      {5'd1, 6'd62}: w_hidden = 3'b111;
      {5'd1, 6'd63}: w_hidden = 3'b111;
      {5'd2, 6'd0}: w_hidden = 3'b010;
      {5'd2, 6'd1}: w_hidden = 3'b001;
      {5'd2, 6'd2}: w_hidden = 3'b101;
      {5'd2, 6'd3}: w_hidden = 3'b101;
      {5'd2, 6'd4}: w_hidden = 3'b111;
      {5'd2, 6'd5}: w_hidden = 3'b010;
      {5'd2, 6'd6}: w_hidden = 3'b001;
      {5'd2, 6'd10}: w_hidden = 3'b101;
      {5'd2, 6'd11}: w_hidden = 3'b110;
      {5'd2, 6'd12}: w_hidden = 3'b001;
      {5'd2, 6'd13}: w_hidden = 3'b011;
      {5'd2, 6'd14}: w_hidden = 3'b011;
      {5'd2, 6'd15}: w_hidden = 3'b001;
      {5'd2, 6'd16}: w_hidden = 3'b111;
      {5'd2, 6'd17}: w_hidden = 3'b111;
      {5'd2, 6'd18}: w_hidden = 3'b101;
      {5'd2, 6'd19}: w_hidden = 3'b101;
      {5'd2, 6'd20}: w_hidden = 3'b011;
      {5'd2, 6'd22}: w_hidden = 3'b110;
      {5'd2, 6'd23}: w_hidden = 3'b110;
      {5'd2, 6'd24}: w_hidden = 3'b111;
      {5'd2, 6'd26}: w_hidden = 3'b110;
      {5'd2, 6'd28}: w_hidden = 3'b011;
      {5'd2, 6'd29}: w_hidden = 3'b111;
      {5'd2, 6'd30}: w_hidden = 3'b101;
      {5'd2, 6'd31}: w_hidden = 3'b110;
      {5'd2, 6'd32}: w_hidden = 3'b111;
      {5'd2, 6'd33}: w_hidden = 3'b111;
      {5'd2, 6'd34}: w_hidden = 3'b110;
      {5'd2, 6'd36}: w_hidden = 3'b010;
      {5'd2, 6'd37}: w_hidden = 3'b001;
      {5'd2, 6'd38}: w_hidden = 3'b001;
      {5'd2, 6'd39}: w_hidden = 3'b001;
      {5'd2, 6'd40}: w_hidden = 3'b001;
      {5'd2, 6'd42}: w_hidden = 3'b110;
      {5'd2, 6'd43}: w_hidden = 3'b101;
      {5'd2, 6'd44}: w_hidden = 3'b111;
      {5'd2, 6'd45}: w_hidden = 3'b001;
      {5'd2, 6'd46}: w_hidden = 3'b001;
      {5'd2, 6'd48}: w_hidden = 3'b001;
      {5'd2, 6'd49}: w_hidden = 3'b001;
      {5'd2, 6'd51}: w_hidden = 3'b001;
      {5'd2, 6'd52}: w_hidden = 3'b001;
      {5'd2, 6'd53}: w_hidden = 3'b010;
      {5'd2, 6'd54}: w_hidden = 3'b001;
      {5'd2, 6'd55}: w_hidden = 3'b001;
      {5'd2, 6'd58}: w_hidden = 3'b001;
      {5'd2, 6'd61}: w_hidden = 3'b001;
      {5'd2, 6'd62}: w_hidden = 3'b001;
      {5'd2, 6'd63}: w_hidden = 3'b010;
      {5'd3, 6'd1}: w_hidden = 3'b001;
      {5'd3, 6'd2}: w_hidden = 3'b001;
      {5'd3, 6'd3}: w_hidden = 3'b111;
      {5'd3, 6'd4}: w_hidden = 3'b111;
      {5'd3, 6'd5}: w_hidden = 3'b001;
      {5'd3, 6'd6}: w_hidden = 3'b010;
      {5'd3, 6'd7}: w_hidden = 3'b111;
      {5'd3, 6'd8}: w_hidden = 3'b010;
      {5'd3, 6'd11}: w_hidden = 3'b111;
      {5'd3, 6'd14}: w_hidden = 3'b001;
      {5'd3, 6'd15}: w_hidden = 3'b001;
      {5'd3, 6'd16}: w_hidden = 3'b001;
      {5'd3, 6'd18}: w_hidden = 3'b001;
      {5'd3, 6'd19}: w_hidden = 3'b010;
      {5'd3, 6'd20}: w_hidden = 3'b011;
      {5'd3, 6'd21}: w_hidden = 3'b010;
      {5'd3, 6'd22}: w_hidden = 3'b010;
      {5'd3, 6'd23}: w_hidden = 3'b011;
      {5'd3, 6'd24}: w_hidden = 3'b001;
      {5'd3, 6'd25}: w_hidden = 3'b001;
      {5'd3, 6'd28}: w_hidden = 3'b111;
      {5'd3, 6'd29}: w_hidden = 3'b110;
      {5'd3, 6'd30}: w_hidden = 3'b101;
      {5'd3, 6'd31}: w_hidden = 3'b111;
      {5'd3, 6'd32}: w_hidden = 3'b111;
      {5'd3, 6'd33}: w_hidden = 3'b111;
      {5'd3, 6'd35}: w_hidden = 3'b111;
      {5'd3, 6'd36}: w_hidden = 3'b111;
      {5'd3, 6'd39}: w_hidden = 3'b111;
      {5'd3, 6'd43}: w_hidden = 3'b111;
      {5'd3, 6'd44}: w_hidden = 3'b001;
      {5'd3, 6'd45}: w_hidden = 3'b001;
      {5'd3, 6'd46}: w_hidden = 3'b111;
      {5'd3, 6'd47}: w_hidden = 3'b110;
      {5'd3, 6'd50}: w_hidden = 3'b010;
      {5'd3, 6'd51}: w_hidden = 3'b001;
      {5'd3, 6'd52}: w_hidden = 3'b001;
      {5'd3, 6'd54}: w_hidden = 3'b110;
      {5'd3, 6'd55}: w_hidden = 3'b101;
      {5'd3, 6'd58}: w_hidden = 3'b010;
      {5'd3, 6'd59}: w_hidden = 3'b001;
      {5'd3, 6'd60}: w_hidden = 3'b110;
      {5'd3, 6'd61}: w_hidden = 3'b101;
      {5'd3, 6'd62}: w_hidden = 3'b110;
      {5'd3, 6'd63}: w_hidden = 3'b110;
      {5'd4, 6'd0}: w_hidden = 3'b110;
      {5'd4, 6'd2}: w_hidden = 3'b001;
      {5'd4, 6'd3}: w_hidden = 3'b001;
      {5'd4, 6'd4}: w_hidden = 3'b110;
      {5'd4, 6'd6}: w_hidden = 3'b111;
      {5'd4, 6'd7}: w_hidden = 3'b111;
      {5'd4, 6'd8}: w_hidden = 3'b001;
      {5'd4, 6'd10}: w_hidden = 3'b001;
      {5'd4, 6'd11}: w_hidden = 3'b111;
      {5'd4, 6'd16}: w_hidden = 3'b010;
      {5'd4, 6'd17}: w_hidden = 3'b010;
      {5'd4, 6'd18}: w_hidden = 3'b010;
      {5'd4, 6'd19}: w_hidden = 3'b111;
      {5'd4, 6'd22}: w_hidden = 3'b001;
      {5'd4, 6'd24}: w_hidden = 3'b010;
      {5'd4, 6'd25}: w_hidden = 3'b010;
      {5'd4, 6'd26}: w_hidden = 3'b010;
      {5'd4, 6'd27}: w_hidden = 3'b111;
      {5'd4, 6'd28}: w_hidden = 3'b110;
      {5'd4, 6'd29}: w_hidden = 3'b111;
      {5'd4, 6'd30}: w_hidden = 3'b111;
      {5'd4, 6'd31}: w_hidden = 3'b001;
      {5'd4, 6'd33}: w_hidden = 3'b010;
      {5'd4, 6'd34}: w_hidden = 3'b011;
      {5'd4, 6'd35}: w_hidden = 3'b110;
      {5'd4, 6'd36}: w_hidden = 3'b110;
      {5'd4, 6'd37}: w_hidden = 3'b110;
      {5'd4, 6'd38}: w_hidden = 3'b111;
      {5'd4, 6'd41}: w_hidden = 3'b011;
      {5'd4, 6'd42}: w_hidden = 3'b011;
      {5'd4, 6'd43}: w_hidden = 3'b101;
      {5'd4, 6'd44}: w_hidden = 3'b110;
      {5'd4, 6'd45}: w_hidden = 3'b111;
      {5'd4, 6'd47}: w_hidden = 3'b111;
      {5'd4, 6'd48}: w_hidden = 3'b001;
      {5'd4, 6'd49}: w_hidden = 3'b011;
      {5'd4, 6'd50}: w_hidden = 3'b011;
      {5'd4, 6'd51}: w_hidden = 3'b001;
      {5'd4, 6'd53}: w_hidden = 3'b111;
      {5'd4, 6'd54}: w_hidden = 3'b111;
      {5'd4, 6'd55}: w_hidden = 3'b110;
      {5'd4, 6'd56}: w_hidden = 3'b001;
      {5'd4, 6'd57}: w_hidden = 3'b010;
      {5'd4, 6'd58}: w_hidden = 3'b010;
      {5'd4, 6'd59}: w_hidden = 3'b010;
      {5'd4, 6'd62}: w_hidden = 3'b111;
      {5'd4, 6'd63}: w_hidden = 3'b110;
      {5'd5, 6'd2}: w_hidden = 3'b101;
      {5'd5, 6'd3}: w_hidden = 3'b111;
      {5'd5, 6'd4}: w_hidden = 3'b111;
      {5'd5, 6'd5}: w_hidden = 3'b101;
      {5'd5, 6'd6}: w_hidden = 3'b001;
      {5'd5, 6'd8}: w_hidden = 3'b001;
      {5'd5, 6'd10}: w_hidden = 3'b101;
      {5'd5, 6'd11}: w_hidden = 3'b101;
      {5'd5, 6'd12}: w_hidden = 3'b101;
      {5'd5, 6'd13}: w_hidden = 3'b101;
      {5'd5, 6'd14}: w_hidden = 3'b111;
      {5'd5, 6'd16}: w_hidden = 3'b010;
      {5'd5, 6'd17}: w_hidden = 3'b001;
      {5'd5, 6'd18}: w_hidden = 3'b010;
      {5'd5, 6'd19}: w_hidden = 3'b001;
      {5'd5, 6'd20}: w_hidden = 3'b001;
      {5'd5, 6'd21}: w_hidden = 3'b001;
      {5'd5, 6'd22}: w_hidden = 3'b001;
      {5'd5, 6'd23}: w_hidden = 3'b010;
      {5'd5, 6'd24}: w_hidden = 3'b010;
      {5'd5, 6'd25}: w_hidden = 3'b010;
      {5'd5, 6'd26}: w_hidden = 3'b011;
      {5'd5, 6'd27}: w_hidden = 3'b001;
      {5'd5, 6'd29}: w_hidden = 3'b001;
      {5'd5, 6'd31}: w_hidden = 3'b111;
      {5'd5, 6'd32}: w_hidden = 3'b001;
      {5'd5, 6'd33}: w_hidden = 3'b011;
      {5'd5, 6'd34}: w_hidden = 3'b010;
      {5'd5, 6'd35}: w_hidden = 3'b001;
      {5'd5, 6'd36}: w_hidden = 3'b010;
      {5'd5, 6'd37}: w_hidden = 3'b010;
      {5'd5, 6'd38}: w_hidden = 3'b111;
      {5'd5, 6'd39}: w_hidden = 3'b110;
      {5'd5, 6'd40}: w_hidden = 3'b101;
      {5'd5, 6'd41}: w_hidden = 3'b110;
      {5'd5, 6'd42}: w_hidden = 3'b110;
      {5'd5, 6'd43}: w_hidden = 3'b111;
      {5'd5, 6'd44}: w_hidden = 3'b111;
      {5'd5, 6'd46}: w_hidden = 3'b110;
      {5'd5, 6'd47}: w_hidden = 3'b111;
      {5'd5, 6'd48}: w_hidden = 3'b110;
      {5'd5, 6'd49}: w_hidden = 3'b101;
      {5'd5, 6'd50}: w_hidden = 3'b110;
      {5'd5, 6'd51}: w_hidden = 3'b111;
      {5'd5, 6'd54}: w_hidden = 3'b111;
      {5'd5, 6'd55}: w_hidden = 3'b110;
      {5'd5, 6'd56}: w_hidden = 3'b001;
      {5'd5, 6'd57}: w_hidden = 3'b001;
      {5'd5, 6'd58}: w_hidden = 3'b111;
      {5'd5, 6'd59}: w_hidden = 3'b010;
      {5'd5, 6'd60}: w_hidden = 3'b010;
      {5'd5, 6'd61}: w_hidden = 3'b111;
      {5'd5, 6'd63}: w_hidden = 3'b111;
      {5'd6, 6'd2}: w_hidden = 3'b001;
      {5'd6, 6'd3}: w_hidden = 3'b001;
      {5'd6, 6'd4}: w_hidden = 3'b001;
      {5'd6, 6'd6}: w_hidden = 3'b111;
      {5'd6, 6'd7}: w_hidden = 3'b111;
      {5'd6, 6'd11}: w_hidden = 3'b001;
      {5'd6, 6'd12}: w_hidden = 3'b001;
      {5'd6, 6'd13}: w_hidden = 3'b111;
      {5'd6, 6'd14}: w_hidden = 3'b111;
      {5'd6, 6'd15}: w_hidden = 3'b111;
      {5'd6, 6'd18}: w_hidden = 3'b111;
      {5'd6, 6'd19}: w_hidden = 3'b111;
      {5'd6, 6'd22}: w_hidden = 3'b001;
      {5'd6, 6'd24}: w_hidden = 3'b101;
      {5'd6, 6'd25}: w_hidden = 3'b111;
      {5'd6, 6'd26}: w_hidden = 3'b111;
      {5'd6, 6'd28}: w_hidden = 3'b001;
      {5'd6, 6'd30}: w_hidden = 3'b111;
      {5'd6, 6'd31}: w_hidden = 3'b110;
      {5'd6, 6'd32}: w_hidden = 3'b101;
      {5'd6, 6'd33}: w_hidden = 3'b101;
      {5'd6, 6'd34}: w_hidden = 3'b110;
      {5'd6, 6'd39}: w_hidden = 3'b010;
      {5'd6, 6'd40}: w_hidden = 3'b001;
      {5'd6, 6'd41}: w_hidden = 3'b101;
      {5'd6, 6'd42}: w_hidden = 3'b101;
      {5'd6, 6'd43}: w_hidden = 3'b101;
      {5'd6, 6'd44}: w_hidden = 3'b101;
      {5'd6, 6'd45}: w_hidden = 3'b001;
      {5'd6, 6'd46}: w_hidden = 3'b011;
      {5'd6, 6'd47}: w_hidden = 3'b011;
      {5'd6, 6'd48}: w_hidden = 3'b010;
      {5'd6, 6'd49}: w_hidden = 3'b010;
      {5'd6, 6'd50}: w_hidden = 3'b011;
      {5'd6, 6'd51}: w_hidden = 3'b010;
      {5'd6, 6'd52}: w_hidden = 3'b010;
      {5'd6, 6'd55}: w_hidden = 3'b111;
      {5'd6, 6'd56}: w_hidden = 3'b001;
      {5'd6, 6'd57}: w_hidden = 3'b010;
      {5'd6, 6'd58}: w_hidden = 3'b010;
      {5'd6, 6'd59}: w_hidden = 3'b001;
      {5'd6, 6'd60}: w_hidden = 3'b001;
      {5'd6, 6'd63}: w_hidden = 3'b101;
      {5'd7, 6'd1}: w_hidden = 3'b111;
      {5'd7, 6'd3}: w_hidden = 3'b111;
      {5'd7, 6'd4}: w_hidden = 3'b111;
      {5'd7, 6'd6}: w_hidden = 3'b110;
      {5'd7, 6'd7}: w_hidden = 3'b111;
      {5'd7, 6'd8}: w_hidden = 3'b111;
      {5'd7, 6'd10}: w_hidden = 3'b111;
      {5'd7, 6'd11}: w_hidden = 3'b110;
      {5'd7, 6'd13}: w_hidden = 3'b001;
      {5'd7, 6'd14}: w_hidden = 3'b001;
      {5'd7, 6'd15}: w_hidden = 3'b001;
      {5'd7, 6'd16}: w_hidden = 3'b111;
      {5'd7, 6'd19}: w_hidden = 3'b110;
      {5'd7, 6'd20}: w_hidden = 3'b111;
      {5'd7, 6'd21}: w_hidden = 3'b001;
      {5'd7, 6'd22}: w_hidden = 3'b010;
      {5'd7, 6'd23}: w_hidden = 3'b010;
      {5'd7, 6'd24}: w_hidden = 3'b111;
      {5'd7, 6'd25}: w_hidden = 3'b111;
      {5'd7, 6'd27}: w_hidden = 3'b111;
      {5'd7, 6'd28}: w_hidden = 3'b101;
      {5'd7, 6'd29}: w_hidden = 3'b101;
      {5'd7, 6'd30}: w_hidden = 3'b101;
      {5'd7, 6'd31}: w_hidden = 3'b101;
      {5'd7, 6'd33}: w_hidden = 3'b111;
      {5'd7, 6'd35}: w_hidden = 3'b010;
      {5'd7, 6'd36}: w_hidden = 3'b001;
      {5'd7, 6'd37}: w_hidden = 3'b110;
      {5'd7, 6'd38}: w_hidden = 3'b101;
      {5'd7, 6'd39}: w_hidden = 3'b101;
      {5'd7, 6'd40}: w_hidden = 3'b010;
      {5'd7, 6'd41}: w_hidden = 3'b010;
      {5'd7, 6'd42}: w_hidden = 3'b001;
      {5'd7, 6'd43}: w_hidden = 3'b010;
      {5'd7, 6'd44}: w_hidden = 3'b010;
      {5'd7, 6'd46}: w_hidden = 3'b110;
      {5'd7, 6'd47}: w_hidden = 3'b110;
      {5'd7, 6'd49}: w_hidden = 3'b001;
      {5'd7, 6'd50}: w_hidden = 3'b001;
      {5'd7, 6'd51}: w_hidden = 3'b010;
      {5'd7, 6'd52}: w_hidden = 3'b010;
      {5'd7, 6'd53}: w_hidden = 3'b011;
      {5'd7, 6'd54}: w_hidden = 3'b011;
      {5'd7, 6'd55}: w_hidden = 3'b011;
      {5'd7, 6'd56}: w_hidden = 3'b111;
      {5'd7, 6'd58}: w_hidden = 3'b001;
      {5'd7, 6'd60}: w_hidden = 3'b001;
      {5'd7, 6'd61}: w_hidden = 3'b010;
      {5'd7, 6'd62}: w_hidden = 3'b011;
      {5'd7, 6'd63}: w_hidden = 3'b011;
      {5'd8, 6'd1}: w_hidden = 3'b111;
      {5'd8, 6'd2}: w_hidden = 3'b110;
      {5'd8, 6'd3}: w_hidden = 3'b111;
      {5'd8, 6'd4}: w_hidden = 3'b001;
      {5'd8, 6'd5}: w_hidden = 3'b111;
      {5'd8, 6'd6}: w_hidden = 3'b111;
      {5'd8, 6'd9}: w_hidden = 3'b111;
      {5'd8, 6'd10}: w_hidden = 3'b110;
      {5'd8, 6'd11}: w_hidden = 3'b111;
      {5'd8, 6'd13}: w_hidden = 3'b111;
      {5'd8, 6'd14}: w_hidden = 3'b111;
      {5'd8, 6'd16}: w_hidden = 3'b111;
      {5'd8, 6'd17}: w_hidden = 3'b111;
      {5'd8, 6'd18}: w_hidden = 3'b111;
      {5'd8, 6'd19}: w_hidden = 3'b111;
      {5'd8, 6'd20}: w_hidden = 3'b110;
      {5'd8, 6'd21}: w_hidden = 3'b111;
      {5'd8, 6'd22}: w_hidden = 3'b111;
      {5'd8, 6'd23}: w_hidden = 3'b111;
      {5'd8, 6'd24}: w_hidden = 3'b111;
      {5'd8, 6'd26}: w_hidden = 3'b111;
      {5'd8, 6'd27}: w_hidden = 3'b110;
      {5'd8, 6'd28}: w_hidden = 3'b101;
      {5'd8, 6'd29}: w_hidden = 3'b111;
      {5'd8, 6'd30}: w_hidden = 3'b111;
      {5'd8, 6'd31}: w_hidden = 3'b110;
      {5'd8, 6'd32}: w_hidden = 3'b010;
      {5'd8, 6'd33}: w_hidden = 3'b011;
      {5'd8, 6'd34}: w_hidden = 3'b011;
      {5'd8, 6'd35}: w_hidden = 3'b001;
      {5'd8, 6'd37}: w_hidden = 3'b010;
      {5'd8, 6'd38}: w_hidden = 3'b010;
      {5'd8, 6'd39}: w_hidden = 3'b010;
      {5'd8, 6'd40}: w_hidden = 3'b001;
      {5'd8, 6'd41}: w_hidden = 3'b001;
      {5'd8, 6'd42}: w_hidden = 3'b011;
      {5'd8, 6'd43}: w_hidden = 3'b010;
      {5'd8, 6'd44}: w_hidden = 3'b011;
      {5'd8, 6'd45}: w_hidden = 3'b010;
      {5'd8, 6'd46}: w_hidden = 3'b010;
      {5'd8, 6'd51}: w_hidden = 3'b001;
      {5'd8, 6'd52}: w_hidden = 3'b001;
      {5'd8, 6'd55}: w_hidden = 3'b001;
      {5'd8, 6'd56}: w_hidden = 3'b001;
      {5'd8, 6'd57}: w_hidden = 3'b111;
      {5'd8, 6'd58}: w_hidden = 3'b111;
      {5'd8, 6'd62}: w_hidden = 3'b111;
      {5'd9, 6'd0}: w_hidden = 3'b110;
      {5'd9, 6'd1}: w_hidden = 3'b101;
      {5'd9, 6'd2}: w_hidden = 3'b111;
      {5'd9, 6'd3}: w_hidden = 3'b101;
      {5'd9, 6'd4}: w_hidden = 3'b101;
      {5'd9, 6'd5}: w_hidden = 3'b101;
      {5'd9, 6'd6}: w_hidden = 3'b101;
      {5'd9, 6'd7}: w_hidden = 3'b110;
      {5'd9, 6'd8}: w_hidden = 3'b011;
      {5'd9, 6'd9}: w_hidden = 3'b011;
      {5'd9, 6'd10}: w_hidden = 3'b010;
      {5'd9, 6'd11}: w_hidden = 3'b011;
      {5'd9, 6'd12}: w_hidden = 3'b001;
      {5'd9, 6'd14}: w_hidden = 3'b110;
      {5'd9, 6'd15}: w_hidden = 3'b101;
      {5'd9, 6'd16}: w_hidden = 3'b010;
      {5'd9, 6'd17}: w_hidden = 3'b011;
      {5'd9, 6'd18}: w_hidden = 3'b011;
      {5'd9, 6'd19}: w_hidden = 3'b010;
      {5'd9, 6'd20}: w_hidden = 3'b011;
      {5'd9, 6'd21}: w_hidden = 3'b001;
      {5'd9, 6'd23}: w_hidden = 3'b111;
      {5'd9, 6'd24}: w_hidden = 3'b101;
      {5'd9, 6'd25}: w_hidden = 3'b101;
      {5'd9, 6'd26}: w_hidden = 3'b101;
      {5'd9, 6'd27}: w_hidden = 3'b110;
      {5'd9, 6'd28}: w_hidden = 3'b111;
      {5'd9, 6'd29}: w_hidden = 3'b001;
      {5'd9, 6'd31}: w_hidden = 3'b111;
      {5'd9, 6'd32}: w_hidden = 3'b101;
      {5'd9, 6'd33}: w_hidden = 3'b111;
      {5'd9, 6'd34}: w_hidden = 3'b111;
      {5'd9, 6'd38}: w_hidden = 3'b111;
      {5'd9, 6'd39}: w_hidden = 3'b111;
      {5'd9, 6'd42}: w_hidden = 3'b001;
      {5'd9, 6'd45}: w_hidden = 3'b111;
      {5'd9, 6'd46}: w_hidden = 3'b001;
      {5'd9, 6'd47}: w_hidden = 3'b001;
      {5'd9, 6'd49}: w_hidden = 3'b001;
      {5'd9, 6'd52}: w_hidden = 3'b111;
      {5'd9, 6'd55}: w_hidden = 3'b001;
      {5'd9, 6'd56}: w_hidden = 3'b001;
      {5'd9, 6'd58}: w_hidden = 3'b001;
      {5'd9, 6'd60}: w_hidden = 3'b111;
      {5'd9, 6'd63}: w_hidden = 3'b001;
      {5'd10, 6'd0}: w_hidden = 3'b111;
      {5'd10, 6'd1}: w_hidden = 3'b101;
      {5'd10, 6'd2}: w_hidden = 3'b111;
      {5'd10, 6'd6}: w_hidden = 3'b111;
      {5'd10, 6'd7}: w_hidden = 3'b111;
      {5'd10, 6'd8}: w_hidden = 3'b111;
      {5'd10, 6'd9}: w_hidden = 3'b111;
      {5'd10, 6'd10}: w_hidden = 3'b111;
      {5'd10, 6'd12}: w_hidden = 3'b001;
      {5'd10, 6'd13}: w_hidden = 3'b001;
      {5'd10, 6'd14}: w_hidden = 3'b001;
      {5'd10, 6'd16}: w_hidden = 3'b110;
      {5'd10, 6'd19}: w_hidden = 3'b010;
      {5'd10, 6'd20}: w_hidden = 3'b011;
      {5'd10, 6'd21}: w_hidden = 3'b011;
      {5'd10, 6'd22}: w_hidden = 3'b010;
      {5'd10, 6'd23}: w_hidden = 3'b001;
      {5'd10, 6'd24}: w_hidden = 3'b001;
      {5'd10, 6'd25}: w_hidden = 3'b010;
      {5'd10, 6'd26}: w_hidden = 3'b001;
      {5'd10, 6'd27}: w_hidden = 3'b111;
      {5'd10, 6'd28}: w_hidden = 3'b101;
      {5'd10, 6'd29}: w_hidden = 3'b111;
      {5'd10, 6'd30}: w_hidden = 3'b001;
      {5'd10, 6'd31}: w_hidden = 3'b001;
      {5'd10, 6'd32}: w_hidden = 3'b011;
      {5'd10, 6'd33}: w_hidden = 3'b001;
      {5'd10, 6'd34}: w_hidden = 3'b001;
      {5'd10, 6'd35}: w_hidden = 3'b111;
      {5'd10, 6'd36}: w_hidden = 3'b101;
      {5'd10, 6'd38}: w_hidden = 3'b001;
      {5'd10, 6'd39}: w_hidden = 3'b001;
      {5'd10, 6'd41}: w_hidden = 3'b111;
      {5'd10, 6'd43}: w_hidden = 3'b111;
      {5'd10, 6'd44}: w_hidden = 3'b110;
      {5'd10, 6'd45}: w_hidden = 3'b001;
      {5'd10, 6'd47}: w_hidden = 3'b111;
      {5'd10, 6'd48}: w_hidden = 3'b111;
      {5'd10, 6'd49}: w_hidden = 3'b111;
      {5'd10, 6'd50}: w_hidden = 3'b111;
      {5'd10, 6'd55}: w_hidden = 3'b111;
      {5'd10, 6'd56}: w_hidden = 3'b110;
      {5'd10, 6'd57}: w_hidden = 3'b111;
      {5'd10, 6'd59}: w_hidden = 3'b001;
      {5'd10, 6'd60}: w_hidden = 3'b001;
      {5'd10, 6'd63}: w_hidden = 3'b111;
      {5'd11, 6'd4}: w_hidden = 3'b111;
      {5'd11, 6'd5}: w_hidden = 3'b111;
      {5'd11, 6'd6}: w_hidden = 3'b110;
      {5'd11, 6'd7}: w_hidden = 3'b111;
      {5'd11, 6'd8}: w_hidden = 3'b111;
      {5'd11, 6'd11}: w_hidden = 3'b111;
      {5'd11, 6'd12}: w_hidden = 3'b111;
      {5'd11, 6'd14}: w_hidden = 3'b001;
      {5'd11, 6'd15}: w_hidden = 3'b001;
      {5'd11, 6'd16}: w_hidden = 3'b111;
      {5'd11, 6'd20}: w_hidden = 3'b111;
      {5'd11, 6'd21}: w_hidden = 3'b001;
      {5'd11, 6'd22}: w_hidden = 3'b011;
      {5'd11, 6'd23}: w_hidden = 3'b011;
      {5'd11, 6'd24}: w_hidden = 3'b111;
      {5'd11, 6'd26}: w_hidden = 3'b001;
      {5'd11, 6'd27}: w_hidden = 3'b001;
      {5'd11, 6'd29}: w_hidden = 3'b110;
      {5'd11, 6'd30}: w_hidden = 3'b110;
      {5'd11, 6'd31}: w_hidden = 3'b110;
      {5'd11, 6'd32}: w_hidden = 3'b110;
      {5'd11, 6'd33}: w_hidden = 3'b111;
      {5'd11, 6'd35}: w_hidden = 3'b011;
      {5'd11, 6'd37}: w_hidden = 3'b101;
      {5'd11, 6'd38}: w_hidden = 3'b101;
      {5'd11, 6'd39}: w_hidden = 3'b101;
      {5'd11, 6'd41}: w_hidden = 3'b111;
      {5'd11, 6'd42}: w_hidden = 3'b001;
      {5'd11, 6'd43}: w_hidden = 3'b011;
      {5'd11, 6'd45}: w_hidden = 3'b101;
      {5'd11, 6'd46}: w_hidden = 3'b101;
      {5'd11, 6'd47}: w_hidden = 3'b101;
      {5'd11, 6'd49}: w_hidden = 3'b001;
      {5'd11, 6'd50}: w_hidden = 3'b001;
      {5'd11, 6'd51}: w_hidden = 3'b011;
      {5'd11, 6'd52}: w_hidden = 3'b101;
      {5'd11, 6'd53}: w_hidden = 3'b101;
      {5'd11, 6'd54}: w_hidden = 3'b101;
      {5'd11, 6'd55}: w_hidden = 3'b101;
      {5'd11, 6'd56}: w_hidden = 3'b111;
      {5'd11, 6'd58}: w_hidden = 3'b001;
      {5'd11, 6'd59}: w_hidden = 3'b011;
      {5'd11, 6'd60}: w_hidden = 3'b110;
      {5'd11, 6'd61}: w_hidden = 3'b101;
      {5'd11, 6'd62}: w_hidden = 3'b101;
      {5'd11, 6'd63}: w_hidden = 3'b101;
      {5'd12, 6'd0}: w_hidden = 3'b010;
      {5'd12, 6'd1}: w_hidden = 3'b010;
      {5'd12, 6'd2}: w_hidden = 3'b010;
      {5'd12, 6'd3}: w_hidden = 3'b010;
      {5'd12, 6'd4}: w_hidden = 3'b010;
      {5'd12, 6'd5}: w_hidden = 3'b001;
      {5'd12, 6'd7}: w_hidden = 3'b001;
      {5'd12, 6'd8}: w_hidden = 3'b111;
      {5'd12, 6'd9}: w_hidden = 3'b001;
      {5'd12, 6'd10}: w_hidden = 3'b010;
      {5'd12, 6'd11}: w_hidden = 3'b010;
      {5'd12, 6'd12}: w_hidden = 3'b011;
      {5'd12, 6'd13}: w_hidden = 3'b001;
      {5'd12, 6'd14}: w_hidden = 3'b001;
      {5'd12, 6'd16}: w_hidden = 3'b101;
      {5'd12, 6'd17}: w_hidden = 3'b101;
      {5'd12, 6'd18}: w_hidden = 3'b101;
      {5'd12, 6'd19}: w_hidden = 3'b101;
      {5'd12, 6'd21}: w_hidden = 3'b001;
      {5'd12, 6'd22}: w_hidden = 3'b001;
      {5'd12, 6'd23}: w_hidden = 3'b001;
      {5'd12, 6'd24}: w_hidden = 3'b101;
      {5'd12, 6'd25}: w_hidden = 3'b101;
      {5'd12, 6'd26}: w_hidden = 3'b101;
      {5'd12, 6'd27}: w_hidden = 3'b110;
      {5'd12, 6'd28}: w_hidden = 3'b001;
      {5'd12, 6'd30}: w_hidden = 3'b111;
      {5'd12, 6'd31}: w_hidden = 3'b111;
      {5'd12, 6'd33}: w_hidden = 3'b111;
      {5'd12, 6'd34}: w_hidden = 3'b001;
      {5'd12, 6'd35}: w_hidden = 3'b001;
      {5'd12, 6'd36}: w_hidden = 3'b001;
      {5'd12, 6'd37}: w_hidden = 3'b111;
      {5'd12, 6'd38}: w_hidden = 3'b111;
      {5'd12, 6'd40}: w_hidden = 3'b001;
      {5'd12, 6'd41}: w_hidden = 3'b010;
      {5'd12, 6'd42}: w_hidden = 3'b010;
      {5'd12, 6'd43}: w_hidden = 3'b001;
      {5'd12, 6'd44}: w_hidden = 3'b111;
      {5'd12, 6'd45}: w_hidden = 3'b111;
      {5'd12, 6'd48}: w_hidden = 3'b010;
      {5'd12, 6'd49}: w_hidden = 3'b001;
      {5'd12, 6'd51}: w_hidden = 3'b111;
      {5'd12, 6'd52}: w_hidden = 3'b111;
      {5'd12, 6'd53}: w_hidden = 3'b111;
      {5'd12, 6'd54}: w_hidden = 3'b111;
      {5'd12, 6'd56}: w_hidden = 3'b001;
      {5'd12, 6'd57}: w_hidden = 3'b001;
      {5'd12, 6'd58}: w_hidden = 3'b111;
      {5'd12, 6'd60}: w_hidden = 3'b111;
      {5'd12, 6'd61}: w_hidden = 3'b111;
      {5'd12, 6'd63}: w_hidden = 3'b110;
      {5'd13, 6'd0}: w_hidden = 3'b001;
      {5'd13, 6'd3}: w_hidden = 3'b001;
      {5'd13, 6'd4}: w_hidden = 3'b001;
      {5'd13, 6'd5}: w_hidden = 3'b010;
      {5'd13, 6'd6}: w_hidden = 3'b001;
      {5'd13, 6'd10}: w_hidden = 3'b001;
      {5'd13, 6'd11}: w_hidden = 3'b010;
      {5'd13, 6'd13}: w_hidden = 3'b110;
      {5'd13, 6'd14}: w_hidden = 3'b101;
      {5'd13, 6'd15}: w_hidden = 3'b110;
      {5'd13, 6'd18}: w_hidden = 3'b001;
      {5'd13, 6'd19}: w_hidden = 3'b011;
      {5'd13, 6'd21}: w_hidden = 3'b110;
      {5'd13, 6'd22}: w_hidden = 3'b110;
      {5'd13, 6'd23}: w_hidden = 3'b111;
      {5'd13, 6'd24}: w_hidden = 3'b110;
      {5'd13, 6'd25}: w_hidden = 3'b001;
      {5'd13, 6'd27}: w_hidden = 3'b011;
      {5'd13, 6'd28}: w_hidden = 3'b110;
      {5'd13, 6'd29}: w_hidden = 3'b101;
      {5'd13, 6'd30}: w_hidden = 3'b110;
      {5'd13, 6'd31}: w_hidden = 3'b111;
      {5'd13, 6'd32}: w_hidden = 3'b111;
      {5'd13, 6'd34}: w_hidden = 3'b010;
      {5'd13, 6'd35}: w_hidden = 3'b010;
      {5'd13, 6'd37}: w_hidden = 3'b111;
      {5'd13, 6'd38}: w_hidden = 3'b111;
      {5'd13, 6'd39}: w_hidden = 3'b110;
      {5'd13, 6'd40}: w_hidden = 3'b101;
      {5'd13, 6'd41}: w_hidden = 3'b101;
      {5'd13, 6'd42}: w_hidden = 3'b101;
      {5'd13, 6'd43}: w_hidden = 3'b101;
      {5'd13, 6'd45}: w_hidden = 3'b111;
      {5'd13, 6'd47}: w_hidden = 3'b001;
      {5'd13, 6'd48}: w_hidden = 3'b110;
      {5'd13, 6'd52}: w_hidden = 3'b001;
      {5'd13, 6'd53}: w_hidden = 3'b001;
      {5'd13, 6'd54}: w_hidden = 3'b010;
      {5'd13, 6'd55}: w_hidden = 3'b010;
      {5'd13, 6'd56}: w_hidden = 3'b010;
      {5'd13, 6'd57}: w_hidden = 3'b011;
      {5'd13, 6'd58}: w_hidden = 3'b001;
      {5'd13, 6'd59}: w_hidden = 3'b001;
      {5'd13, 6'd62}: w_hidden = 3'b110;
      {5'd14, 6'd0}: w_hidden = 3'b001;
      {5'd14, 6'd1}: w_hidden = 3'b110;
      {5'd14, 6'd2}: w_hidden = 3'b111;
      {5'd14, 6'd3}: w_hidden = 3'b001;
      {5'd14, 6'd4}: w_hidden = 3'b010;
      {5'd14, 6'd5}: w_hidden = 3'b001;
      {5'd14, 6'd7}: w_hidden = 3'b001;
      {5'd14, 6'd8}: w_hidden = 3'b111;
      {5'd14, 6'd9}: w_hidden = 3'b111;
      {5'd14, 6'd12}: w_hidden = 3'b001;
      {5'd14, 6'd13}: w_hidden = 3'b001;
      {5'd14, 6'd14}: w_hidden = 3'b111;
      {5'd14, 6'd15}: w_hidden = 3'b111;
      {5'd14, 6'd16}: w_hidden = 3'b111;
      {5'd14, 6'd18}: w_hidden = 3'b111;
      {5'd14, 6'd19}: w_hidden = 3'b111;
      {5'd14, 6'd20}: w_hidden = 3'b111;
      {5'd14, 6'd22}: w_hidden = 3'b001;
      {5'd14, 6'd24}: w_hidden = 3'b111;
      {5'd14, 6'd26}: w_hidden = 3'b001;
      {5'd14, 6'd27}: w_hidden = 3'b010;
      {5'd14, 6'd29}: w_hidden = 3'b001;
      {5'd14, 6'd30}: w_hidden = 3'b001;
      {5'd14, 6'd31}: w_hidden = 3'b001;
      {5'd14, 6'd33}: w_hidden = 3'b010;
      {5'd14, 6'd34}: w_hidden = 3'b011;
      {5'd14, 6'd35}: w_hidden = 3'b011;
      {5'd14, 6'd36}: w_hidden = 3'b011;
      {5'd14, 6'd37}: w_hidden = 3'b001;
      {5'd14, 6'd40}: w_hidden = 3'b001;
      {5'd14, 6'd41}: w_hidden = 3'b001;
      {5'd14, 6'd42}: w_hidden = 3'b001;
      {5'd14, 6'd44}: w_hidden = 3'b001;
      {5'd14, 6'd45}: w_hidden = 3'b001;
      {5'd14, 6'd46}: w_hidden = 3'b001;
      {5'd14, 6'd47}: w_hidden = 3'b001;
      {5'd14, 6'd48}: w_hidden = 3'b111;
      {5'd14, 6'd49}: w_hidden = 3'b110;
      {5'd14, 6'd50}: w_hidden = 3'b110;
      {5'd14, 6'd51}: w_hidden = 3'b111;
      {5'd14, 6'd54}: w_hidden = 3'b111;
      {5'd14, 6'd56}: w_hidden = 3'b111;
      {5'd14, 6'd57}: w_hidden = 3'b111;
      {5'd14, 6'd58}: w_hidden = 3'b111;
      {5'd14, 6'd60}: w_hidden = 3'b001;
      {5'd14, 6'd61}: w_hidden = 3'b111;
      {5'd14, 6'd62}: w_hidden = 3'b110;
      {5'd14, 6'd63}: w_hidden = 3'b110;
      {5'd15, 6'd1}: w_hidden = 3'b110;
      {5'd15, 6'd2}: w_hidden = 3'b110;
      {5'd15, 6'd3}: w_hidden = 3'b111;
      {5'd15, 6'd5}: w_hidden = 3'b001;
      {5'd15, 6'd9}: w_hidden = 3'b111;
      {5'd15, 6'd10}: w_hidden = 3'b111;
      {5'd15, 6'd11}: w_hidden = 3'b111;
      {5'd15, 6'd12}: w_hidden = 3'b111;
      {5'd15, 6'd16}: w_hidden = 3'b001;
      {5'd15, 6'd20}: w_hidden = 3'b001;
      {5'd15, 6'd21}: w_hidden = 3'b001;
      {5'd15, 6'd22}: w_hidden = 3'b001;
      {5'd15, 6'd24}: w_hidden = 3'b001;
      {5'd15, 6'd25}: w_hidden = 3'b001;
      {5'd15, 6'd27}: w_hidden = 3'b101;
      {5'd15, 6'd29}: w_hidden = 3'b001;
      {5'd15, 6'd30}: w_hidden = 3'b001;
      {5'd15, 6'd31}: w_hidden = 3'b001;
      {5'd15, 6'd33}: w_hidden = 3'b110;
      {5'd15, 6'd34}: w_hidden = 3'b101;
      {5'd15, 6'd35}: w_hidden = 3'b101;
      {5'd15, 6'd36}: w_hidden = 3'b010;
      {5'd15, 6'd37}: w_hidden = 3'b010;
      {5'd15, 6'd38}: w_hidden = 3'b001;
      {5'd15, 6'd40}: w_hidden = 3'b101;
      {5'd15, 6'd41}: w_hidden = 3'b101;
      {5'd15, 6'd42}: w_hidden = 3'b101;
      {5'd15, 6'd43}: w_hidden = 3'b111;
      {5'd15, 6'd44}: w_hidden = 3'b011;
      {5'd15, 6'd45}: w_hidden = 3'b001;
      {5'd15, 6'd46}: w_hidden = 3'b111;
      {5'd15, 6'd47}: w_hidden = 3'b111;
      {5'd15, 6'd48}: w_hidden = 3'b101;
      {5'd15, 6'd49}: w_hidden = 3'b101;
      {5'd15, 6'd50}: w_hidden = 3'b110;
      {5'd15, 6'd51}: w_hidden = 3'b001;
      {5'd15, 6'd52}: w_hidden = 3'b010;
      {5'd15, 6'd53}: w_hidden = 3'b001;
      {5'd15, 6'd56}: w_hidden = 3'b111;
      {5'd15, 6'd57}: w_hidden = 3'b111;
      {5'd15, 6'd59}: w_hidden = 3'b001;
      {5'd15, 6'd60}: w_hidden = 3'b010;
      {5'd15, 6'd61}: w_hidden = 3'b001;
      {5'd15, 6'd63}: w_hidden = 3'b001;
      {5'd16, 6'd0}: w_hidden = 3'b111;
      {5'd16, 6'd2}: w_hidden = 3'b111;
      {5'd16, 6'd4}: w_hidden = 3'b001;
      {5'd16, 6'd5}: w_hidden = 3'b001;
      {5'd16, 6'd6}: w_hidden = 3'b010;
      {5'd16, 6'd7}: w_hidden = 3'b111;
      {5'd16, 6'd8}: w_hidden = 3'b001;
      {5'd16, 6'd9}: w_hidden = 3'b111;
      {5'd16, 6'd10}: w_hidden = 3'b110;
      {5'd16, 6'd11}: w_hidden = 3'b111;
      {5'd16, 6'd12}: w_hidden = 3'b010;
      {5'd16, 6'd14}: w_hidden = 3'b110;
      {5'd16, 6'd15}: w_hidden = 3'b101;
      {5'd16, 6'd16}: w_hidden = 3'b010;
      {5'd16, 6'd18}: w_hidden = 3'b111;
      {5'd16, 6'd19}: w_hidden = 3'b111;
      {5'd16, 6'd20}: w_hidden = 3'b011;
      {5'd16, 6'd21}: w_hidden = 3'b001;
      {5'd16, 6'd22}: w_hidden = 3'b110;
      {5'd16, 6'd23}: w_hidden = 3'b101;
      {5'd16, 6'd25}: w_hidden = 3'b001;
      {5'd16, 6'd26}: w_hidden = 3'b001;
      {5'd16, 6'd27}: w_hidden = 3'b111;
      {5'd16, 6'd28}: w_hidden = 3'b011;
      {5'd16, 6'd29}: w_hidden = 3'b010;
      {5'd16, 6'd30}: w_hidden = 3'b110;
      {5'd16, 6'd31}: w_hidden = 3'b101;
      {5'd16, 6'd32}: w_hidden = 3'b101;
      {5'd16, 6'd33}: w_hidden = 3'b001;
      {5'd16, 6'd34}: w_hidden = 3'b010;
      {5'd16, 6'd35}: w_hidden = 3'b001;
      {5'd16, 6'd36}: w_hidden = 3'b011;
      {5'd16, 6'd37}: w_hidden = 3'b001;
      {5'd16, 6'd38}: w_hidden = 3'b101;
      {5'd16, 6'd39}: w_hidden = 3'b101;
      {5'd16, 6'd40}: w_hidden = 3'b101;
      {5'd16, 6'd41}: w_hidden = 3'b101;
      {5'd16, 6'd42}: w_hidden = 3'b111;
      {5'd16, 6'd44}: w_hidden = 3'b001;
      {5'd16, 6'd45}: w_hidden = 3'b110;
      {5'd16, 6'd46}: w_hidden = 3'b101;
      {5'd16, 6'd47}: w_hidden = 3'b101;
      {5'd16, 6'd48}: w_hidden = 3'b101;
      {5'd16, 6'd49}: w_hidden = 3'b101;
      {5'd16, 6'd50}: w_hidden = 3'b110;
      {5'd16, 6'd51}: w_hidden = 3'b110;
      {5'd16, 6'd52}: w_hidden = 3'b111;
      {5'd16, 6'd53}: w_hidden = 3'b111;
      {5'd16, 6'd54}: w_hidden = 3'b101;
      {5'd16, 6'd55}: w_hidden = 3'b111;
      {5'd16, 6'd56}: w_hidden = 3'b110;
      {5'd16, 6'd59}: w_hidden = 3'b110;
      {5'd16, 6'd60}: w_hidden = 3'b111;
      {5'd16, 6'd61}: w_hidden = 3'b001;
      {5'd16, 6'd62}: w_hidden = 3'b010;
      {5'd16, 6'd63}: w_hidden = 3'b111;
      {5'd17, 6'd0}: w_hidden = 3'b111;
      {5'd17, 6'd3}: w_hidden = 3'b001;
      {5'd17, 6'd5}: w_hidden = 3'b010;
      {5'd17, 6'd6}: w_hidden = 3'b001;
      {5'd17, 6'd7}: w_hidden = 3'b001;
      {5'd17, 6'd8}: w_hidden = 3'b111;
      {5'd17, 6'd11}: w_hidden = 3'b111;
      {5'd17, 6'd12}: w_hidden = 3'b111;
      {5'd17, 6'd13}: w_hidden = 3'b111;
      {5'd17, 6'd14}: w_hidden = 3'b101;
      {5'd17, 6'd15}: w_hidden = 3'b101;
      {5'd17, 6'd16}: w_hidden = 3'b110;
      {5'd17, 6'd17}: w_hidden = 3'b111;
      {5'd17, 6'd18}: w_hidden = 3'b110;
      {5'd17, 6'd19}: w_hidden = 3'b110;
      {5'd17, 6'd20}: w_hidden = 3'b101;
      {5'd17, 6'd21}: w_hidden = 3'b101;
      {5'd17, 6'd22}: w_hidden = 3'b101;
      {5'd17, 6'd23}: w_hidden = 3'b101;
      {5'd17, 6'd24}: w_hidden = 3'b110;
      {5'd17, 6'd26}: w_hidden = 3'b001;
      {5'd17, 6'd27}: w_hidden = 3'b010;
      {5'd17, 6'd28}: w_hidden = 3'b010;
      {5'd17, 6'd32}: w_hidden = 3'b001;
      {5'd17, 6'd33}: w_hidden = 3'b010;
      {5'd17, 6'd34}: w_hidden = 3'b010;
      {5'd17, 6'd35}: w_hidden = 3'b010;
      {5'd17, 6'd36}: w_hidden = 3'b001;
      {5'd17, 6'd37}: w_hidden = 3'b010;
      {5'd17, 6'd38}: w_hidden = 3'b010;
      {5'd17, 6'd39}: w_hidden = 3'b011;
      {5'd17, 6'd41}: w_hidden = 3'b111;
      {5'd17, 6'd42}: w_hidden = 3'b001;
      {5'd17, 6'd43}: w_hidden = 3'b001;
      {5'd17, 6'd44}: w_hidden = 3'b001;
      {5'd17, 6'd45}: w_hidden = 3'b010;
      {5'd17, 6'd46}: w_hidden = 3'b011;
      {5'd17, 6'd47}: w_hidden = 3'b011;
      {5'd17, 6'd48}: w_hidden = 3'b111;
      {5'd17, 6'd50}: w_hidden = 3'b111;
      {5'd17, 6'd52}: w_hidden = 3'b110;
      {5'd17, 6'd53}: w_hidden = 3'b110;
      {5'd17, 6'd54}: w_hidden = 3'b111;
      {5'd17, 6'd55}: w_hidden = 3'b110;
      {5'd17, 6'd57}: w_hidden = 3'b111;
      {5'd17, 6'd60}: w_hidden = 3'b101;
      {5'd17, 6'd61}: w_hidden = 3'b111;
      {5'd17, 6'd62}: w_hidden = 3'b101;
      {5'd17, 6'd63}: w_hidden = 3'b101;
      {5'd18, 6'd0}: w_hidden = 3'b010;
      {5'd18, 6'd1}: w_hidden = 3'b011;
      {5'd18, 6'd2}: w_hidden = 3'b010;
      {5'd18, 6'd3}: w_hidden = 3'b001;
      {5'd18, 6'd5}: w_hidden = 3'b001;
      {5'd18, 6'd6}: w_hidden = 3'b001;
      {5'd18, 6'd7}: w_hidden = 3'b001;
      {5'd18, 6'd8}: w_hidden = 3'b001;
      {5'd18, 6'd9}: w_hidden = 3'b010;
      {5'd18, 6'd10}: w_hidden = 3'b011;
      {5'd18, 6'd11}: w_hidden = 3'b001;
      {5'd18, 6'd12}: w_hidden = 3'b010;
      {5'd18, 6'd13}: w_hidden = 3'b010;
      {5'd18, 6'd14}: w_hidden = 3'b010;
      {5'd18, 6'd15}: w_hidden = 3'b010;
      {5'd18, 6'd17}: w_hidden = 3'b010;
      {5'd18, 6'd18}: w_hidden = 3'b010;
      {5'd18, 6'd21}: w_hidden = 3'b001;
      {5'd18, 6'd22}: w_hidden = 3'b001;
      {5'd18, 6'd23}: w_hidden = 3'b001;
      {5'd18, 6'd24}: w_hidden = 3'b001;
      {5'd18, 6'd25}: w_hidden = 3'b001;
      {5'd18, 6'd27}: w_hidden = 3'b010;
      {5'd18, 6'd28}: w_hidden = 3'b001;
      {5'd18, 6'd29}: w_hidden = 3'b001;
      {5'd18, 6'd32}: w_hidden = 3'b110;
      {5'd18, 6'd33}: w_hidden = 3'b101;
      {5'd18, 6'd34}: w_hidden = 3'b111;
      {5'd18, 6'd35}: w_hidden = 3'b001;
      {5'd18, 6'd36}: w_hidden = 3'b010;
      {5'd18, 6'd37}: w_hidden = 3'b001;
      {5'd18, 6'd39}: w_hidden = 3'b111;
      {5'd18, 6'd40}: w_hidden = 3'b101;
      {5'd18, 6'd41}: w_hidden = 3'b101;
      {5'd18, 6'd42}: w_hidden = 3'b101;
      {5'd18, 6'd43}: w_hidden = 3'b101;
      {5'd18, 6'd44}: w_hidden = 3'b101;
      {5'd18, 6'd45}: w_hidden = 3'b110;
      {5'd18, 6'd46}: w_hidden = 3'b111;
      {5'd18, 6'd47}: w_hidden = 3'b110;
      {5'd18, 6'd48}: w_hidden = 3'b110;
      {5'd18, 6'd49}: w_hidden = 3'b111;
      {5'd18, 6'd51}: w_hidden = 3'b111;
      {5'd18, 6'd52}: w_hidden = 3'b111;
      {5'd18, 6'd53}: w_hidden = 3'b110;
      {5'd18, 6'd55}: w_hidden = 3'b111;
      {5'd18, 6'd56}: w_hidden = 3'b111;
      {5'd18, 6'd57}: w_hidden = 3'b111;
      {5'd18, 6'd60}: w_hidden = 3'b101;
      {5'd18, 6'd61}: w_hidden = 3'b110;
      {5'd18, 6'd62}: w_hidden = 3'b110;
      {5'd18, 6'd63}: w_hidden = 3'b110;
      {5'd19, 6'd0}: w_hidden = 3'b001;
      {5'd19, 6'd1}: w_hidden = 3'b111;
      {5'd19, 6'd2}: w_hidden = 3'b111;
      {5'd19, 6'd3}: w_hidden = 3'b001;
      {5'd19, 6'd6}: w_hidden = 3'b111;
      {5'd19, 6'd13}: w_hidden = 3'b111;
      {5'd19, 6'd14}: w_hidden = 3'b111;
      {5'd19, 6'd17}: w_hidden = 3'b001;
      {5'd19, 6'd18}: w_hidden = 3'b001;
      {5'd19, 6'd19}: w_hidden = 3'b001;
      {5'd19, 6'd20}: w_hidden = 3'b111;
      {5'd19, 6'd21}: w_hidden = 3'b111;
      {5'd19, 6'd24}: w_hidden = 3'b111;
      {5'd19, 6'd25}: w_hidden = 3'b111;
      {5'd19, 6'd26}: w_hidden = 3'b111;
      {5'd19, 6'd31}: w_hidden = 3'b111;
      {5'd19, 6'd32}: w_hidden = 3'b101;
      {5'd19, 6'd33}: w_hidden = 3'b101;
      {5'd19, 6'd34}: w_hidden = 3'b111;
      {5'd19, 6'd35}: w_hidden = 3'b011;
      {5'd19, 6'd37}: w_hidden = 3'b111;
      {5'd19, 6'd38}: w_hidden = 3'b110;
      {5'd19, 6'd39}: w_hidden = 3'b111;
      {5'd19, 6'd40}: w_hidden = 3'b101;
      {5'd19, 6'd41}: w_hidden = 3'b101;
      {5'd19, 6'd42}: w_hidden = 3'b011;
      {5'd19, 6'd43}: w_hidden = 3'b011;
      {5'd19, 6'd44}: w_hidden = 3'b110;
      {5'd19, 6'd45}: w_hidden = 3'b110;
      {5'd19, 6'd46}: w_hidden = 3'b111;
      {5'd19, 6'd48}: w_hidden = 3'b101;
      {5'd19, 6'd49}: w_hidden = 3'b111;
      {5'd19, 6'd50}: w_hidden = 3'b010;
      {5'd19, 6'd51}: w_hidden = 3'b010;
      {5'd19, 6'd52}: w_hidden = 3'b001;
      {5'd19, 6'd53}: w_hidden = 3'b001;
      {5'd19, 6'd54}: w_hidden = 3'b001;
      {5'd19, 6'd55}: w_hidden = 3'b001;
      {5'd19, 6'd57}: w_hidden = 3'b001;
      {5'd19, 6'd59}: w_hidden = 3'b001;
      {5'd19, 6'd63}: w_hidden = 3'b010;
      default: w_hidden = 3'b000;
    endcase
  end

  always @(*) begin
    case ({neuron[3:0], syn[4:0]})
      {4'd0, 5'd0}: w_output = 3'b001;
      {4'd0, 5'd3}: w_output = 3'b001;
      {4'd0, 5'd4}: w_output = 3'b011;
      {4'd0, 5'd5}: w_output = 3'b110;
      {4'd0, 5'd6}: w_output = 3'b111;
      {4'd0, 5'd7}: w_output = 3'b110;
      {4'd0, 5'd10}: w_output = 3'b011;
      {4'd0, 5'd11}: w_output = 3'b110;
      {4'd0, 5'd12}: w_output = 3'b111;
      {4'd0, 5'd13}: w_output = 3'b110;
      {4'd0, 5'd15}: w_output = 3'b101;
      {4'd0, 5'd17}: w_output = 3'b110;
      {4'd0, 5'd18}: w_output = 3'b101;
      {4'd0, 5'd19}: w_output = 3'b001;
      {4'd1, 5'd0}: w_output = 3'b110;
      {4'd1, 5'd1}: w_output = 3'b111;
      {4'd1, 5'd2}: w_output = 3'b011;
      {4'd1, 5'd3}: w_output = 3'b110;
      {4'd1, 5'd4}: w_output = 3'b001;
      {4'd1, 5'd5}: w_output = 3'b101;
      {4'd1, 5'd6}: w_output = 3'b101;
      {4'd1, 5'd7}: w_output = 3'b111;
      {4'd1, 5'd8}: w_output = 3'b110;
      {4'd1, 5'd9}: w_output = 3'b111;
      {4'd1, 5'd10}: w_output = 3'b001;
      {4'd1, 5'd11}: w_output = 3'b011;
      {4'd1, 5'd12}: w_output = 3'b001;
      {4'd1, 5'd13}: w_output = 3'b011;
      {4'd1, 5'd14}: w_output = 3'b110;
      {4'd1, 5'd15}: w_output = 3'b011;
      {4'd1, 5'd16}: w_output = 3'b001;
      {4'd1, 5'd17}: w_output = 3'b110;
      {4'd1, 5'd18}: w_output = 3'b101;
      {4'd1, 5'd19}: w_output = 3'b010;
      {4'd2, 5'd0}: w_output = 3'b010;
      {4'd2, 5'd1}: w_output = 3'b101;
      {4'd2, 5'd2}: w_output = 3'b110;
      {4'd2, 5'd5}: w_output = 3'b111;
      {4'd2, 5'd6}: w_output = 3'b001;
      {4'd2, 5'd7}: w_output = 3'b010;
      {4'd2, 5'd8}: w_output = 3'b001;
      {4'd2, 5'd9}: w_output = 3'b011;
      {4'd2, 5'd10}: w_output = 3'b110;
      {4'd2, 5'd11}: w_output = 3'b101;
      {4'd2, 5'd12}: w_output = 3'b011;
      {4'd2, 5'd13}: w_output = 3'b111;
      {4'd2, 5'd14}: w_output = 3'b110;
      {4'd2, 5'd15}: w_output = 3'b001;
      {4'd2, 5'd16}: w_output = 3'b110;
      {4'd2, 5'd17}: w_output = 3'b011;
      {4'd2, 5'd18}: w_output = 3'b101;
      {4'd2, 5'd19}: w_output = 3'b001;
      {4'd3, 5'd0}: w_output = 3'b010;
      {4'd3, 5'd1}: w_output = 3'b101;
      {4'd3, 5'd2}: w_output = 3'b010;
      {4'd3, 5'd3}: w_output = 3'b001;
      {4'd3, 5'd4}: w_output = 3'b101;
      {4'd3, 5'd5}: w_output = 3'b001;
      {4'd3, 5'd6}: w_output = 3'b011;
      {4'd3, 5'd7}: w_output = 3'b111;
      {4'd3, 5'd8}: w_output = 3'b110;
      {4'd3, 5'd9}: w_output = 3'b011;
      {4'd3, 5'd10}: w_output = 3'b110;
      {4'd3, 5'd11}: w_output = 3'b111;
      {4'd3, 5'd12}: w_output = 3'b001;
      {4'd3, 5'd13}: w_output = 3'b001;
      {4'd3, 5'd15}: w_output = 3'b110;
      {4'd3, 5'd16}: w_output = 3'b110;
      {4'd3, 5'd17}: w_output = 3'b111;
      {4'd3, 5'd18}: w_output = 3'b111;
      {4'd3, 5'd19}: w_output = 3'b101;
      {4'd4, 5'd0}: w_output = 3'b110;
      {4'd4, 5'd1}: w_output = 3'b101;
      {4'd4, 5'd3}: w_output = 3'b110;
      {4'd4, 5'd4}: w_output = 3'b111;
      {4'd4, 5'd5}: w_output = 3'b010;
      {4'd4, 5'd6}: w_output = 3'b101;
      {4'd4, 5'd8}: w_output = 3'b011;
      {4'd4, 5'd9}: w_output = 3'b101;
      {4'd4, 5'd10}: w_output = 3'b110;
      {4'd4, 5'd11}: w_output = 3'b010;
      {4'd4, 5'd12}: w_output = 3'b101;
      {4'd4, 5'd13}: w_output = 3'b110;
      {4'd4, 5'd14}: w_output = 3'b001;
      {4'd4, 5'd15}: w_output = 3'b110;
      {4'd4, 5'd17}: w_output = 3'b111;
      {4'd4, 5'd18}: w_output = 3'b011;
      {4'd4, 5'd19}: w_output = 3'b101;
      {4'd5, 5'd0}: w_output = 3'b101;
      {4'd5, 5'd1}: w_output = 3'b011;
      {4'd5, 5'd2}: w_output = 3'b010;
      {4'd5, 5'd3}: w_output = 3'b010;
      {4'd5, 5'd4}: w_output = 3'b111;
      {4'd5, 5'd5}: w_output = 3'b001;
      {4'd5, 5'd6}: w_output = 3'b010;
      {4'd5, 5'd7}: w_output = 3'b010;
      {4'd5, 5'd8}: w_output = 3'b110;
      {4'd5, 5'd9}: w_output = 3'b111;
      {4'd5, 5'd10}: w_output = 3'b001;
      {4'd5, 5'd11}: w_output = 3'b010;
      {4'd5, 5'd12}: w_output = 3'b110;
      {4'd5, 5'd13}: w_output = 3'b001;
      {4'd5, 5'd15}: w_output = 3'b101;
      {4'd5, 5'd16}: w_output = 3'b101;
      {4'd5, 5'd17}: w_output = 3'b001;
      {4'd5, 5'd18}: w_output = 3'b111;
      {4'd5, 5'd19}: w_output = 3'b101;
      {4'd6, 5'd0}: w_output = 3'b101;
      {4'd6, 5'd2}: w_output = 3'b001;
      {4'd6, 5'd4}: w_output = 3'b011;
      {4'd6, 5'd5}: w_output = 3'b110;
      {4'd6, 5'd6}: w_output = 3'b111;
      {4'd6, 5'd7}: w_output = 3'b001;
      {4'd6, 5'd8}: w_output = 3'b010;
      {4'd6, 5'd9}: w_output = 3'b101;
      {4'd6, 5'd10}: w_output = 3'b110;
      {4'd6, 5'd11}: w_output = 3'b110;
      {4'd6, 5'd12}: w_output = 3'b101;
      {4'd6, 5'd13}: w_output = 3'b111;
      {4'd6, 5'd15}: w_output = 3'b110;
      {4'd6, 5'd16}: w_output = 3'b111;
      {4'd6, 5'd17}: w_output = 3'b011;
      {4'd6, 5'd18}: w_output = 3'b101;
      {4'd6, 5'd19}: w_output = 3'b010;
      {4'd7, 5'd0}: w_output = 3'b011;
      {4'd7, 5'd1}: w_output = 3'b111;
      {4'd7, 5'd2}: w_output = 3'b101;
      {4'd7, 5'd4}: w_output = 3'b110;
      {4'd7, 5'd5}: w_output = 3'b010;
      {4'd7, 5'd6}: w_output = 3'b101;
      {4'd7, 5'd7}: w_output = 3'b101;
      {4'd7, 5'd8}: w_output = 3'b110;
      {4'd7, 5'd9}: w_output = 3'b011;
      {4'd7, 5'd11}: w_output = 3'b001;
      {4'd7, 5'd12}: w_output = 3'b011;
      {4'd7, 5'd13}: w_output = 3'b110;
      {4'd7, 5'd14}: w_output = 3'b101;
      {4'd7, 5'd15}: w_output = 3'b010;
      {4'd7, 5'd17}: w_output = 3'b010;
      {4'd7, 5'd18}: w_output = 3'b001;
      {4'd7, 5'd19}: w_output = 3'b111;
      {4'd8, 5'd0}: w_output = 3'b111;
      {4'd8, 5'd1}: w_output = 3'b110;
      {4'd8, 5'd3}: w_output = 3'b001;
      {4'd8, 5'd4}: w_output = 3'b010;
      {4'd8, 5'd5}: w_output = 3'b111;
      {4'd8, 5'd6}: w_output = 3'b111;
      {4'd8, 5'd7}: w_output = 3'b001;
      {4'd8, 5'd8}: w_output = 3'b101;
      {4'd8, 5'd10}: w_output = 3'b110;
      {4'd8, 5'd12}: w_output = 3'b111;
      {4'd8, 5'd13}: w_output = 3'b110;
      {4'd8, 5'd14}: w_output = 3'b011;
      {4'd8, 5'd16}: w_output = 3'b110;
      {4'd8, 5'd17}: w_output = 3'b110;
      {4'd8, 5'd18}: w_output = 3'b111;
      {4'd8, 5'd19}: w_output = 3'b010;
      {4'd9, 5'd1}: w_output = 3'b110;
      {4'd9, 5'd2}: w_output = 3'b101;
      {4'd9, 5'd3}: w_output = 3'b111;
      {4'd9, 5'd4}: w_output = 3'b110;
      {4'd9, 5'd5}: w_output = 3'b001;
      {4'd9, 5'd6}: w_output = 3'b010;
      {4'd9, 5'd7}: w_output = 3'b110;
      {4'd9, 5'd8}: w_output = 3'b001;
      {4'd9, 5'd10}: w_output = 3'b001;
      {4'd9, 5'd11}: w_output = 3'b010;
      {4'd9, 5'd12}: w_output = 3'b101;
      {4'd9, 5'd13}: w_output = 3'b111;
      {4'd9, 5'd14}: w_output = 3'b001;
      {4'd9, 5'd15}: w_output = 3'b111;
      {4'd9, 5'd16}: w_output = 3'b010;
      {4'd9, 5'd17}: w_output = 3'b101;
      {4'd9, 5'd18}: w_output = 3'b010;
      {4'd9, 5'd19}: w_output = 3'b101;
      default: w_output = 3'b000;
    endcase
  end

  // ---------------------------------------------------------------------------
  // 5x7 font: neuron labels, the answer, the example digits, and T, L, F
  // ---------------------------------------------------------------------------
  wire in_answer = (pix_x[9:7] == 4) && (pix_x[6:4] < 5) && (pix_y >= 336) && (pix_y < 448);
  wire [2:0] answer_row = pix_y[6:4] - 3'd5;

  wire [3:0] font_digit = loading ? example : in_answer ? answer : pix_y[8:5];
  wire [2:0] font_row = loading ? load_row : in_answer ? answer_row : pix_y[4:2];
  wire [2:0] font_col = in_answer ? pix_x[6:4] : pix_x[4:2];

  reg [4:0] font;
  always @(*) begin
    case ({font_digit, font_row})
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
      {4'd10, 3'd0}: font = 5'b01110;
      {4'd10, 3'd1}: font = 5'b10001;
      {4'd10, 3'd2}: font = 5'b00001;
      {4'd10, 3'd3}: font = 5'b00110;
      {4'd10, 3'd4}: font = 5'b00100;
      {4'd10, 3'd5}: font = 5'b00000;
      {4'd10, 3'd6}: font = 5'b00100;
      {4'd11, 3'd0}: font = 5'b11111;
      {4'd11, 3'd1}: font = 5'b00100;
      {4'd11, 3'd2}: font = 5'b00100;
      {4'd11, 3'd3}: font = 5'b00100;
      {4'd11, 3'd4}: font = 5'b00100;
      {4'd11, 3'd5}: font = 5'b00100;
      {4'd11, 3'd6}: font = 5'b00100;
      {4'd12, 3'd0}: font = 5'b10000;
      {4'd12, 3'd1}: font = 5'b10000;
      {4'd12, 3'd2}: font = 5'b10000;
      {4'd12, 3'd3}: font = 5'b10000;
      {4'd12, 3'd4}: font = 5'b10000;
      {4'd12, 3'd5}: font = 5'b10000;
      {4'd12, 3'd6}: font = 5'b11111;
      {4'd13, 3'd0}: font = 5'b11111;
      {4'd13, 3'd1}: font = 5'b10000;
      {4'd13, 3'd2}: font = 5'b10000;
      {4'd13, 3'd3}: font = 5'b11110;
      {4'd13, 3'd4}: font = 5'b10000;
      {4'd13, 3'd5}: font = 5'b10000;
      {4'd13, 3'd6}: font = 5'b10000;
      default: font = 5'b00000;
    endcase
  end
  assign font_bits = font;
  wire font_dot = (font & (5'b10000 >> font_col)) != 0;

  // ---------------------------------------------------------------------------
  // Display
  // ---------------------------------------------------------------------------
  localparam [5:0] BLACK  = 6'b00_00_00;
  localparam [5:0] GRAY   = 6'b01_01_01;
  localparam [5:0] WHITE  = 6'b11_11_11;
  localparam [5:0] RED    = 6'b11_00_00;
  localparam [5:0] GREEN  = 6'b00_11_00;
  localparam [5:0] CYAN   = 6'b00_11_11;
  localparam [5:0] BLUE   = 6'b00_01_11;
  localparam [5:0] YELLOW = 6'b11_11_00;
  localparam [5:0] ORANGE = 6'b11_10_00;

  // Drawing grid: 8x8 cells of 32x32 pixels, x = 0..255, y = 0..255
  wire in_grid = (pix_x < 256) && (pix_y < 256);
  wire [2:0] cell_x = pix_x[7:5];
  wire [2:0] cell_y = pix_y[7:5];
  wire [7:0] cell_row = image[cell_y];
  wire cell_on = (cell_row & (8'b1000_0000 >> cell_x)) != 0;
  wire cell_edge = (pix_x[4:2] == 0) || (pix_x[4:2] == 7) || (pix_y[4:2] == 0) || (pix_y[4:2] == 7);
  wire cell_line = (pix_x[4:0] == 0) || (pix_y[4:0] == 0);
  wire cell_mid = (pix_x[4:3] == 1 || pix_x[4:3] == 2) && (pix_y[4:3] == 1 || pix_y[4:3] == 2);
  wire cell_spike = cell_on && ((cell_x[0] ^ cell_y[0]) == step[0]);
  wire at_cursor = (cell_x == cur_x) && (cell_y == cur_y);

  // Hidden neurons: 16x16 squares under the grid, y = 288..303
  wire in_hidden = (pix_y[9:4] == 18) && (pix_x[9:4] <= {1'b0, LAST_HIDDEN});
  wire hidden_dot = hidden_fired[pix_x[8:4]];
  wire hidden_box = (pix_x[3:0] != 0) && (pix_x[3:0] != 15) && (pix_y[3:0] != 0) && (pix_y[3:0] != 15);

  // Output neuron rows: 32 lines each, y = 0..319
  wire in_rows = (pix_y < 320);
  wire bar_line = (pix_y[4:3] == 1) || (pix_y[4:3] == 2);
  wire [9:0] fired_shift = fired >> pix_y[8:5];
  wire in_set = (pix_y >= 352) && (pix_y < 448);   // rows 11, 12, 13: T, L, F
  wire in_label = (in_rows || in_set) && (pix_x[9:5] == 10);  // x = 320..351
  wire [6:0] bar_x = pix_x[6:0] - 7'd96;           // 0..127 from x = 352 and again from x = 480
  wire [4:0] bar_unit = bar_x[6:2];                // potential: 4 pixels per unit
  wire in_bar = in_rows && (pix_x >= 352) && (pix_x < 480);
  wire in_slider = in_set && (pix_x >= 352) && (pix_x < 416);  // 4 positions
  wire [1:0] slider = (pix_y[6:5] == 3) ? set_threshold : (pix_y[6:5] == 0) ? set_leak : set_fault;
  wire in_count = in_rows && (pix_x >= 480) && (pix_x < 608);  // 8 pixels per spike
  wire at_threshold = (bar_unit == {1'b0, out_threshold});

  reg [5:0] color;
  always @(*) begin
    color = BLACK;
    if (in_grid) begin
      if (at_cursor && cell_edge) color = YELLOW;
      else if (cell_spike && cell_mid) color = BLUE;
      else if (cell_on && ~cell_edge) color = WHITE;
      else if (cell_line) color = GRAY;
    end else if (in_hidden) begin
      if (hidden_box) color = hidden_dot ? ORANGE : GRAY;
    end else if (in_label) begin
      if (font_dot) color = (answer == pix_y[8:5]) ? GREEN : WHITE;
    end else if (in_bar) begin
      if (at_threshold) color = RED;
      else if (bar_line && mem_potential > bar_unit) color = fired_shift[0] ? YELLOW : CYAN;
    end else if (in_count) begin
      if (bar_line && bar_x[2:0] != 0 && mem_spikes > bar_x[6:3])
        color = (answer == pix_y[8:5]) ? GREEN : YELLOW;
    end else if (in_slider) begin
      if (bar_line && bar_x[3:1] != 0) color = (bar_x[5:4] == slider) ? YELLOW : GRAY;
    end else if (in_answer) begin
      if (font_dot) color = GREEN;
    end
  end

  always @(posedge clk) begin
    if (~rst_n) {R, G, B} <= 0;
    else {R, G, B} <= video_active ? color : BLACK;
  end

  // Suppress unused signals warning
  wire _unused_ok = &{ena, ui_in[7], ui_in[3], uio_in, inp_present, fired_shift[9:1], v_new[6:5]};

endmodule

`default_nettype wire
