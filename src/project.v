/*
 * Copyright (c) 2025 Uri Shaked
 * SPDX-License-Identifier: Apache-2.0
 *
 * BREAKOUT - a small game for the Tiny Tapeout VGA Playground.
 *
 * How to play:
 *   1. Click the gamepad icon (top right) to turn on gamepad mode.
 *   2. Click on the game screen, so the keys do not go to the code editor.
 *   3. Left / Right arrow = move the paddle, Up arrow = launch the ball.
 *
 * Break all the bricks to reach the next, faster level. You have 3 lives.
 * Hit the ball with the side of the paddle to send it off at a sharper angle.
 */

`default_nettype none

module tt_um_shrimp_bouncyball (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // VGA signals
  wire hsync;
  wire vsync;
  reg [1:0] R;
  reg [1:0] G;
  reg [1:0] B;
  wire video_active;
  wire [9:0] pix_x;
  wire [9:0] pix_y;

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
  wire inp_b, inp_y, inp_select, inp_start, inp_up, inp_down, inp_left, inp_right, inp_a, inp_x, inp_l, inp_r;
  wire inp_present;

  gamepad_pmod_single driver (
      // Inputs:
      .rst_n(rst_n),
      .clk(clk),
      .pmod_data(ui_in[6]),
      .pmod_clk(ui_in[5]),
      .pmod_latch(ui_in[4]),
      // Outputs:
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
  // Game settings (change these to tune the game)
  // ---------------------------------------------------------------------------
  localparam [9:0] PADDLE_W     = 80;   // paddle width
  localparam [9:0] PADDLE_Y     = 440;  // paddle top edge
  localparam [9:0] PADDLE_STEP  = 8;    // paddle speed (positions must stay a multiple of this)
  localparam [9:0] PADDLE_START = 280;
  localparam [9:0] PADDLE_MAX   = 640 - PADDLE_W;
  localparam [9:0] BALL_REST_Y  = PADDLE_Y - 8;  // ball (8x8) sitting on the paddle
  localparam [3:0] SPEED_START  = 7;    // vertical ball speed on level 1 (1 to 10)
  localparam [3:0] SPEED_MAX    = 10;   // each level adds 1, up to this speed
  localparam [1:0] LIVES_START  = 3;

  // Colors {R, G, B}
  localparam [5:0] BLACK  = 6'b00_00_00;
  localparam [5:0] GRAY   = 6'b01_01_01;
  localparam [5:0] WHITE  = 6'b11_11_11;
  localparam [5:0] RED    = 6'b11_00_00;
  localparam [5:0] ORANGE = 6'b11_10_00;
  localparam [5:0] GREEN  = 6'b00_11_00;
  localparam [5:0] CYAN   = 6'b00_11_11;
  localparam [5:0] YELLOW = 6'b11_11_00;

  // ---------------------------------------------------------------------------
  // Game state
  // ---------------------------------------------------------------------------
  localparam [1:0] ST_READY = 0;  // ball sits on the paddle
  localparam [1:0] ST_PLAY  = 1;  // ball is moving
  localparam [1:0] ST_OVER  = 2;  // no lives left

  reg [1:0] state;
  reg [9:0] paddle_x;
  reg [9:0] ball_x, ball_y;
  reg       dir_right, dir_down;
  reg [2:0] speed_x;
  reg [3:0] speed_y;
  reg [9:0] bricks[0:3];             // 4 rows of 10 bricks, 1 = brick is there
  reg [1:0] lives;
  reg [3:0] score_2, score_1, score_0;  // decimal digits (a fixed 0 is drawn after them)
  reg       fire_prev;
  reg [3:0] beep_time;
  reg [1:0] beep_tone;

  // The game moves one step per frame, just after the visible area was drawn
  wire frame_tick = (pix_x == 0) && (pix_y == 480);

  wire fire = inp_up | inp_a | inp_b | inp_start;
  wire fire_pressed = fire & ~fire_prev;

  // Where the ball goes next
  wire [9:0] step_x = {7'b0, speed_x};
  wire [9:0] step_y = {6'b0, speed_y};
  wire [9:0] next_x = dir_right ? ball_x + step_x : ball_x - step_x;
  wire [9:0] next_y = dir_down ? ball_y + step_y : ball_y - step_y;

  // Walls
  wire hit_side = dir_right ? (next_x > 632) : (ball_x < step_x);
  wire hit_top = ~dir_down && (next_y < 32);
  wire ball_lost = dir_down && (next_y >= 472);

  // Bricks: look at the corner of the ball that moves first.
  // Bricks are 64x16 and start at y=64, so row and column are just address bits.
  wire [9:0] corner_x = dir_right ? next_x + 7 : next_x;
  wire [9:0] corner_y = dir_down ? next_y + 7 : next_y;
  wire [9:0] corner_y_now = dir_down ? ball_y + 7 : ball_y;
  wire [9:0] hit_row_bits = bricks[corner_y[5:4]];
  wire [9:0] hit_mask = 10'd1 << corner_x[9:6];
  wire hit_brick = ~hit_side && (corner_y[9:6] == 1) && ((hit_row_bits & hit_mask) != 0);
  wire hit_from_side = (corner_y_now[9:4] == corner_y[9:4]);
  wire all_clear = (bricks[0] | bricks[1] | bricks[2] | bricks[3]) == 0;

  // Paddle
  wire hit_paddle = dir_down && (ball_y <= BALL_REST_Y) && (next_y >= BALL_REST_Y) &&
                    (ball_x + 8 > paddle_x) && (ball_x < paddle_x + PADDLE_W);
  wire [9:0] paddle_spot = ball_x + 8 - paddle_x;  // 1 (left end) to 87 (right end)

  always @(posedge clk) begin
    if (~rst_n) begin
      state     <= ST_READY;
      paddle_x  <= PADDLE_START;
      ball_x    <= PADDLE_START + 36;
      ball_y    <= BALL_REST_Y;
      dir_right <= 1;
      dir_down  <= 0;
      speed_x   <= 4;
      speed_y   <= SPEED_START;
      bricks[0] <= 10'h3ff;
      bricks[1] <= 10'h3ff;
      bricks[2] <= 10'h3ff;
      bricks[3] <= 10'h3ff;
      lives     <= LIVES_START;
      score_2   <= 0;
      score_1   <= 0;
      score_0   <= 0;
      fire_prev <= 0;
      beep_time <= 0;
      beep_tone <= 0;
    end else if (frame_tick) begin
      fire_prev <= fire;
      if (beep_time != 0) beep_time <= beep_time - 1;

      // Move the paddle
      if (state != ST_OVER) begin
        if (inp_left && ~inp_right && paddle_x != 0) paddle_x <= paddle_x - PADDLE_STEP;
        if (inp_right && ~inp_left && paddle_x != PADDLE_MAX) paddle_x <= paddle_x + PADDLE_STEP;
      end

      case (state)
        ST_READY: begin
          ball_x   <= paddle_x + 36;
          ball_y   <= BALL_REST_Y;
          dir_down <= 0;
          speed_x  <= 4;
          if (fire_pressed) state <= ST_PLAY;
        end

        ST_PLAY: begin
          if (all_clear) begin
            // Next level: new bricks, faster ball
            bricks[0] <= 10'h3ff;
            bricks[1] <= 10'h3ff;
            bricks[2] <= 10'h3ff;
            bricks[3] <= 10'h3ff;
            if (speed_y != SPEED_MAX) speed_y <= speed_y + 1;
            state <= ST_READY;
          end else if (ball_lost) begin
            lives     <= lives - 1;
            state     <= (lives == 1) ? ST_OVER : ST_READY;
            beep_time <= 15;
            beep_tone <= 2;
          end else if (hit_brick) begin
            bricks[corner_y[5:4]] <= hit_row_bits & ~hit_mask;
            if (hit_from_side) dir_right <= ~dir_right;
            else dir_down <= ~dir_down;
            beep_time <= 3;
            beep_tone <= 0;
            // Add one to the decimal score
            if (score_0 != 9) score_0 <= score_0 + 1;
            else begin
              score_0 <= 0;
              if (score_1 != 9) score_1 <= score_1 + 1;
              else begin
                score_1 <= 0;
                score_2 <= (score_2 == 9) ? 0 : score_2 + 1;
              end
            end
          end else begin
            if (hit_side) dir_right <= ~dir_right;
            else ball_x <= next_x;

            if (hit_top) dir_down <= 1;
            else if (hit_paddle) begin
              dir_down  <= 0;
              ball_y    <= BALL_REST_Y;
              beep_time <= 3;
              beep_tone <= 1;
              // The place where the ball lands on the paddle sets the angle
              if (paddle_spot < 16) begin
                dir_right <= 0;
                speed_x   <= 5;
              end else if (paddle_spot < 32) begin
                dir_right <= 0;
                speed_x   <= 4;
              end else if (paddle_spot < 57) begin
                speed_x   <= 2;
              end else if (paddle_spot < 73) begin
                dir_right <= 1;
                speed_x   <= 4;
              end else begin
                dir_right <= 1;
                speed_x   <= 5;
              end
            end else ball_y <= next_y;
          end
        end

        default: begin  // ST_OVER: press Up to start a new game
          if (fire_pressed) begin
            state     <= ST_READY;
            paddle_x  <= PADDLE_START;
            speed_y   <= SPEED_START;
            bricks[0] <= 10'h3ff;
            bricks[1] <= 10'h3ff;
            bricks[2] <= 10'h3ff;
            bricks[3] <= 10'h3ff;
            lives     <= LIVES_START;
            score_2   <= 0;
            score_1   <= 0;
            score_0   <= 0;
          end
        end
      endcase
    end
  end

  // ---------------------------------------------------------------------------
  // Sound: short beeps on uio[7] (Tiny Tapeout audio Pmod)
  // ---------------------------------------------------------------------------
  wire beep_wave = (beep_tone == 0) ? pix_y[4] : (beep_tone == 1) ? pix_y[5] : pix_y[6];
  assign uio_out = {(beep_time != 0) & beep_wave, 7'b0};
  assign uio_oe  = 8'b1000_0000;

  // ---------------------------------------------------------------------------
  // Text: score line at the top, big message in the middle
  // ---------------------------------------------------------------------------
  // Character codes: 0-9 are the digits (0 is also "O" and 5 is also "S")
  localparam [4:0] CH_O = 0, CH_S = 5, CH_A = 10, CH_C = 11, CH_E = 12, CH_G = 13, CH_M = 14;
  localparam [4:0] CH_P = 15, CH_R = 16, CH_U = 17, CH_V = 18, CH_SPACE = 31;

  wire in_hud = (pix_y[9:5] == 0);                        // y = 0..31
  wire in_msg = (pix_y[9:6] == 4) && (state != ST_PLAY);  // y = 256..319
  wire game_over = (state == ST_OVER);

  // Score text uses 4x4 pixel dots, the message uses 8x8 pixel dots
  wire [9:0] msg_x = game_over ? pix_x + 16 : pix_x;
  wire [5:0] char_pos = in_hud ? pix_x[9:4] : {1'b0, msg_x[9:5]};
  wire [1:0] char_col = in_hud ? pix_x[3:2] : msg_x[4:3];
  wire [2:0] char_row = in_hud ? pix_y[4:2] : pix_y[5:3];

  reg [4:0] char_code;
  always @(*) begin
    char_code = CH_SPACE;
    if (in_hud) begin
      case (char_pos)
        1: char_code = CH_S;
        2: char_code = CH_C;
        3: char_code = CH_O;
        4: char_code = CH_R;
        5: char_code = CH_E;
        7: char_code = {1'b0, score_2};
        8: char_code = {1'b0, score_1};
        9: char_code = {1'b0, score_0};
        10: char_code = 0;
        default: char_code = CH_SPACE;
      endcase
    end else if (game_over) begin
      case (char_pos)
        6: char_code = CH_G;
        7: char_code = CH_A;
        8: char_code = CH_M;
        9: char_code = CH_E;
        11: char_code = CH_O;
        12: char_code = CH_V;
        13: char_code = CH_E;
        14: char_code = CH_R;
        default: char_code = CH_SPACE;
      endcase
    end else begin
      case (char_pos)
        6: char_code = CH_P;
        7: char_code = CH_R;
        8: char_code = CH_E;
        9: char_code = CH_S;
        10: char_code = CH_S;
        12: char_code = CH_U;
        13: char_code = CH_P;
        default: char_code = CH_SPACE;
      endcase
    end
  end

  // 3x5 font, one group of 3 bits per row, top row first
  reg [14:0] font;
  always @(*) begin
    case (char_code)
      0: font = 15'b111_101_101_101_111;
      1: font = 15'b010_110_010_010_111;
      2: font = 15'b111_001_111_100_111;
      3: font = 15'b111_001_111_001_111;
      4: font = 15'b101_101_111_001_001;
      5: font = 15'b111_100_111_001_111;
      6: font = 15'b111_100_111_101_111;
      7: font = 15'b111_001_001_001_001;
      8: font = 15'b111_101_111_101_111;
      9: font = 15'b111_101_111_001_111;
      CH_A: font = 15'b111_101_111_101_101;
      CH_C: font = 15'b111_100_100_100_111;
      CH_E: font = 15'b111_100_111_100_111;
      CH_G: font = 15'b111_100_101_101_111;
      CH_M: font = 15'b101_111_111_101_101;
      CH_P: font = 15'b111_101_111_100_100;
      CH_R: font = 15'b110_101_110_101_101;
      CH_U: font = 15'b101_101_101_101_111;
      CH_V: font = 15'b101_101_101_101_010;
      default: font = 15'b0;
    endcase
  end

  reg [2:0] font_row;
  always @(*) begin
    case (char_row)
      1: font_row = font[14:12];
      2: font_row = font[11:9];
      3: font_row = font[8:6];
      4: font_row = font[5:3];
      5: font_row = font[2:0];
      default: font_row = 3'b0;
    endcase
  end

  wire text_dot = (char_col == 0) ? font_row[2] :
                  (char_col == 1) ? font_row[1] :
                  (char_col == 2) ? font_row[0] : 1'b0;

  // ---------------------------------------------------------------------------
  // Lives: up to three hearts at the top right (x = 544, 576, 608)
  // ---------------------------------------------------------------------------
  reg [7:0] heart_row;
  always @(*) begin
    case (pix_y[4:1])
      3: heart_row = 8'b01100110;
      4: heart_row = 8'b11111111;
      5: heart_row = 8'b11111111;
      6: heart_row = 8'b11111111;
      7: heart_row = 8'b01111110;
      8: heart_row = 8'b00111100;
      9: heart_row = 8'b00011000;
      default: heart_row = 8'b0;
    endcase
  end

  wire heart_on = (pix_x[9:5] == 17 && lives == 3) ||
                  (pix_x[9:5] == 18 && lives >= 2) ||
                  (pix_x[9:5] == 19 && lives != 0);
  wire heart_dot = heart_on && ~pix_x[4] && heart_row[3'd7-pix_x[3:1]];

  // ---------------------------------------------------------------------------
  // Bricks, paddle and ball
  // ---------------------------------------------------------------------------
  wire [9:0] draw_row_bits = bricks[pix_y[5:4]];
  wire [9:0] draw_mask = 10'd1 << pix_x[9:6];
  wire brick_dot = (pix_y[9:6] == 1) && ((draw_row_bits & draw_mask) != 0) &&
                   (pix_x[5:1] != 0) && (pix_y[3:1] != 0);
  wire brick_shadow = (pix_y[3:1] == 7);

  reg [5:0] brick_color;
  always @(*) begin
    case (pix_y[5:4])
      0: brick_color = RED;
      1: brick_color = ORANGE;
      2: brick_color = GREEN;
      default: brick_color = CYAN;
    endcase
  end

  wire paddle_dot = (pix_y >= PADDLE_Y) && (pix_y < PADDLE_Y + 8) &&
                    (pix_x >= paddle_x) && (pix_x < paddle_x + PADDLE_W);

  wire [9:0] ball_dx = pix_x - ball_x;
  wire [9:0] ball_dy = pix_y - ball_y;
  wire ball_corner = (ball_dx[2:0] == 0 || ball_dx[2:0] == 7) &&
                     (ball_dy[2:0] == 0 || ball_dy[2:0] == 7);
  wire ball_dot = (ball_dx[9:3] == 0) && (ball_dy[9:3] == 0) && ~ball_corner && ~game_over;

  // ---------------------------------------------------------------------------
  // RGB output logic
  // ---------------------------------------------------------------------------
  reg [5:0] color;
  always @(*) begin
    color = BLACK;
    if (in_hud) begin
      if (pix_y[4:1] == 15) color = GRAY;  // line under the score
      else if (text_dot) color = WHITE;
      else if (heart_dot) color = RED;
    end else if (ball_dot) color = WHITE;
    else if (paddle_dot) color = YELLOW;
    else if (brick_dot) color = brick_shadow ? (brick_color & 6'b10_10_10) : brick_color;
    else if (in_msg && text_dot) color = game_over ? RED : WHITE;
  end

  always @(posedge clk) begin
    if (~rst_n) begin
      R <= 0;
      G <= 0;
      B <= 0;
    end else begin
      if (video_active) begin
        {R, G, B} <= color;
      end else begin
        {R, G, B} <= 0;
      end
    end
  end

  // Suppress unused signals warning
  wire _unused_ok = &{ena, ui_in[7], ui_in[3:0], uio_in, inp_y, inp_select, inp_down,
                      inp_x, inp_l, inp_r, inp_present,
                      corner_x[5:0], corner_y[3:0], corner_y_now[3:0], msg_x[2:0]};

endmodule
