// SPDX-License-Identifier: GPL-3.0-only
`default_nettype none

// CRT Adjust: H-Size, H-Position, V-Size and V-Shift, to fit the picture to a
// CRT on the analog output. The four controls, and the way each of them lets
// the monitor stay locked, are those of github.com/rmonic79/MiSTer-CRT-Adjust.
//
// The native picture is written to a ring of 16 lines and shown from it by a
// timing generator of this module's own. Everything before the outputs keeps
// the native timing: the framebuffer fetch, the vertical blank interrupt and
// so the game.
//
// - An output frame starts with the native HSync before picture line 0 and
//   lasts one native frame whatever the settings, so the frame rate does not
//   change.
// - V-Size +1 gives that frame one line fewer, each of them longer, so the
//   picture's 240 cover more of the tube; -1 gives it one more. The frame's
//   clocks are divided among its lines as evenly as whole clocks allow: a line
//   is the quotient, or one clock longer. The line rate changes with V-Size
//   and the monitor has to follow it: 14.9 to 16.3 kHz from the native timing,
//   15.2 to 16.7 kHz from the 60 Hz CRT one. V-Size therefore moves to a new
//   setting one line at a time, HOLD_FRAMES frames apart, which a monitor's
//   horizontal hold can follow where it would lose a jump. +8 is the limit:
//   it leaves 13 or 14 lines between pictures, and VSync starts on the first.
//   The other amounts change once V-Size has arrived, so a picture that will
//   be clear of both syncs there is clear of them on the way too.
// - A picture line is shown once it has been written whole. Shown faster than
//   it is written, below V-Size 0, the picture has to start later for its last
//   line to have been: 16 lines at -16, where a line is still read out before
//   its place in the ring is written again.
// - A pixel is 8 clocks, and H-Size changes that in eighths of a clock: an
//   output pixel lasts P = 64 + h_size eighths. A step is 1/64 of the width,
//   and -16..+15 is 75%..123%.
// - The picture's centre keeps its native distance from the middle of the
//   line, so neither H-Size nor V-Size moves it sideways and H-Position alone
//   does. The length of a line is taken from the first one of the frame, which
//   is always blank, so every picture line starts as far from HSync.
// - VSync is counted in lines from picture line 224, so there is one for each
//   picture however the settings change. V-Size takes half of its lines from
//   before the picture and half from after, which keeps the picture's centre
//   as long after VSync; V-Shift moves VSync the other way.
// - VSync changes as far into a line as the native one does, after its HSync
//   and back porch. With every amount at 0 the output is therefore the native
//   video a line later, composite sync included. It also leaves MiSTer's
//   scaler time to store the picture's last line, however little there is
//   after it: the scaler goes on to its next frame buffer as VSync starts.
// - de_out is the picture's own output window, so while the picture is clear
//   of both sync pulses the HDMI scaler and the HPS count the native number of
//   pixels per line and lines per frame, and nothing the picture holds is cut.
//   The scaler's picture is therefore unchanged; the adjustment shows on the
//   analog output and direct video, which keep the video's own timing. Their
//   OSD centres itself in that window, so it moves with the picture.
// - Settings can push the picture into a sync pulse. Video is blanked during
//   HSync, in every line VSync touches and in any line past it, so the lines
//   that are left always come together, between one VSync and the next. A few
//   blank lines among them would look like the end of a frame to MiSTer's OSD,
//   which could then place the menu where it never shows.
// - The clock by which lines differ would make the text of MiSTer's OSD ragged.
//   The OSD steps along a line in pixels of its own, the picture's width / 512
//   in whole clocks, from the end of the picture on the line before, and
//   centres its text by half the number of steps in that one. So the last pixel
//   of a longer line is the clock longer, which leaves the same time between
//   pictures; and with V-Size not 0 the last pixel of every line is held, six
//   clocks at most, until the picture is an odd number of whole OSD pixels
//   wide. Lines that then count one step apart still have the same half.
// - Settings are taken at the start of an output frame, HOLD_FRAMES frames
//   apart, so each frame is drawn with one set of them. CRT Adjust turns on and
//   off there too, a few clocks into an HSync that both the native video and
//   the adjusted one are in and with no picture on either. Turning off, V-Size
//   and V-Shift go back to 0 first. Off, every output is its input.
// - When the pixels or the lines of the picture change in number, MiSTer counts
//   the clocks of the next frame, VSync to VSync, and works out the colour
//   carrier of composite and S-Video from that until they change again. The
//   settings move VSync, so they are held for HOLD_FRAMES frames after a change
//   of the crop or the timing as well, and the frame MiSTer counts is a native
//   one long. A change of timing can leave both numbers as they were here;
//   shown_60hz tells MiSTer of it.
module ki_crt_adjust #(
  // The core's two timings, in pixels and lines. In both, the picture is the
  // first 320 x 240 and HSync is columns 336..367.
  parameter int H_TOTAL           = 406,
  parameter int V_TOTAL           = 261,
  parameter int V_SYNC_START      = 244,
  parameter int H_TOTAL_60HZ      = 398,
  parameter int V_TOTAL_60HZ      = 262,
  parameter int V_SYNC_START_60HZ = 243,
  // Frames from one change of the settings to the next, 1 to 16. Three is the
  // fewest for MiSTer's count: it can end on the VSync of the second frame
  // after a change. With three, V-Size reaches any setting within a second,
  // before MiSTer first reads the frame time of a game it has loaded.
  parameter int HOLD_FRAMES       = 3
) (
  input  wire              clk,
  input  wire              ce_pixel,    // first clock of a pixel
  input  wire        [9:0] h_count,
  input  wire        [9:0] v_count,
  input  wire              crt_60hz,    // which timing the counts are in
  input  wire        [3:0] crop,        // columns cut from either side
  input  wire              enable,
  input  wire signed [4:0] h_size,      // +1 = 1/64 wider
  input  wire signed [5:0] h_position,  // +1 = one native pixel right
  input  wire signed [4:0] v_size,      // +1 = one line fewer, -16..+8
  input  wire signed [4:0] v_shift,     // +1 = one line down
  input  wire        [7:0] r_in,        // five bits, the top three repeated
  input  wire        [7:0] g_in,
  input  wire        [7:0] b_in,
  input  wire              hsync_n_in,
  input  wire              vsync_n_in,
  input  wire              de_in,       // active video, crop included
  output wire              ce_out,
  output wire        [7:0] r_out,
  output wire        [7:0] g_out,
  output wire        [7:0] b_out,
  output wire              hsync_n_out,
  output wire              vsync_n_out,
  output wire              de_out,
  output wire              shown_60hz   // which timing the outputs are in
);
  localparam int WIDTH        = 320;
  localparam int HEIGHT       = 240;
  localparam int H_SYNC_START = 336;
  localparam int RING_LINES   = 16;

  // Lines from picture line 224 to VSync: each timing's own, and the fewest
  // that keep VSync out of the picture. Counting starts there because V-Shift
  // can bring VSync 15 lines forward.
  localparam int VSYNC_FROM      = HEIGHT - 16;
  localparam int VSYNC_WAIT      = V_SYNC_START - VSYNC_FROM;
  localparam int VSYNC_WAIT_60HZ = V_SYNC_START_60HZ - VSYNC_FROM;
  localparam int VSYNC_WAIT_MIN  = HEIGHT - VSYNC_FROM;

  // Clocks from the start of HSync to where VSync changes: column 0.
  localparam int VSYNC_AT      = 8 * (H_TOTAL - H_SYNC_START);
  localparam int VSYNC_AT_60HZ = 8 * (H_TOTAL_60HZ - H_SYNC_START);

  // From the middle of a line, counted from the start of HSync, to the centre
  // of the picture: 8 (H_TOTAL - H_SYNC_START + WIDTH / 2) - 8 H_TOTAL / 2.
  localparam int CENTRE      = 4 * H_TOTAL - 8 * (H_SYNC_START - WIDTH / 2);
  localparam int CENTRE_60HZ = 4 * H_TOTAL_60HZ - 8 * (H_SYNC_START - WIDTH / 2);

  // Extra lines put off picture line 0 by the picture's share of them, 240 in
  // V_TOTAL, rounded up to a whole line. That is all of them, until the share
  // of the lines between pictures comes to a whole line too, with this many.
  localparam int SOONER      = (V_TOTAL + V_TOTAL - HEIGHT - 1) / (V_TOTAL - HEIGHT);
  localparam int SOONER_60HZ = (V_TOTAL_60HZ + V_TOTAL_60HZ - HEIGHT - 1) /
                               (V_TOTAL_60HZ - HEIGHT);

  // The native HSync before picture line 0: the last clock of an output frame.
  wire frame_end = ce_pixel && (h_count == 10'(H_SYNC_START)) &&
                   (v_count == (crt_60hz ? 10'(V_TOTAL_60HZ - 1) : 10'(V_TOTAL - 1)));

  // ---- Settings ----------------------------------------------------------
  logic              on = 1'b0;
  logic              timing_60hz = 1'b0;
  logic        [3:0] cut = '0;
  logic signed [4:0] size = '0;
  logic signed [5:0] position = '0;
  logic signed [4:0] shift = '0;
  logic signed [4:0] height = '0;        // V-Size, on its way to the setting
  logic        [8:0] lines = 9'(V_TOTAL);
  logic       [19:0] frame_clocks = 20'(8 * H_TOTAL * V_TOTAL);
  logic        [3:0] hold_frames = '0;   // frames to pass before the next change

  wire              native_changes = (crop != cut) || (crt_60hz != timing_60hz);
  wire              held = native_changes || (hold_frames != '0);
  wire signed [4:0] height_set = enable ? v_size : 5'sd0;
  logic signed [4:0] height_next;
  always_comb begin
    height_next = height;
    if (!held) begin
      if (height < height_set)
        height_next = height + 5'sd1;
      else if (height > height_set)
        height_next = height - 5'sd1;
    end
  end
  wire signed [9:0] lines_fewer = height_next;

  always_ff @(posedge clk) begin
    if (frame_end) begin
      timing_60hz  <= crt_60hz;
      cut          <= crop;
      height       <= height_next;
      lines        <= 9'((crt_60hz ? 10'(V_TOTAL_60HZ) : 10'(V_TOTAL)) -
                         $unsigned(lines_fewer));
      frame_clocks <= crt_60hz ? 20'(8 * H_TOTAL_60HZ * V_TOTAL_60HZ)
                               : 20'(8 * H_TOTAL * V_TOTAL);
      hold_frames  <= (native_changes || (hold_frames == '0)) ? 4'(HOLD_FRAMES - 1)
                                                              : hold_frames - 4'd1;
    end
    if (frame_end && !held) begin
      on <= enable || (height != '0) || (shift != '0);
      if (!enable) begin
        size     <= '0;
        position <= '0;
        shift    <= '0;
      end else if (height_next == height_set) begin
        size     <= h_size;
        position <= h_position;
        shift    <= v_shift;
      end
    end
  end
  assign shown_60hz = timing_60hz;

  // What they make of the frame, worked out during its first line.
  logic        [4:0] first_line = 5'd1;  // the output line picture line 0 is on
  logic signed [6:0] vsync_base = 7'(VSYNC_WAIT);
  logic        [5:0] vsync_wait_set = 6'(VSYNC_WAIT);
  logic        [6:0] period = 7'd64;
  logic       [14:0] width_eighths = '0; // half the picture's, so / 4 is all
  logic signed [11:0] start_base = '0;

  wire signed [4:0] height_half = (height + $signed({4'd0, height[4]})) >>> 1;
  wire        [4:0] extra = 5'd0 - $unsigned(height);
  wire signed [6:0] base = timing_60hz ? 7'(VSYNC_WAIT_60HZ) : 7'(VSYNC_WAIT);
  wire signed [6:0] wait_centred = base - height_half;
  wire signed [11:0] centre = timing_60hz ? 12'(CENTRE_60HZ) : 12'(CENTRE);
  wire signed [11:0] half_width = {1'b0, width_eighths[13:3]};
  wire signed [11:0] moved = {{3{position[5]}}, position, 3'b000};

  always_ff @(posedge clk) begin
    if (!height[4])
      first_line <= 5'd1;
    else if (extra >= (timing_60hz ? 5'(SOONER_60HZ) : 5'(SOONER)))
      first_line <= extra;
    else
      first_line <= extra + 5'd1;

    vsync_base     <= (wait_centred < 7'(VSYNC_WAIT_MIN)) ? 7'(VSYNC_WAIT_MIN)
                                                          : wait_centred;
    vsync_wait_set <= 6'(vsync_base - shift);

    period        <= 7'd64 + {{2{size[4]}}, size};
    width_eighths <= (8'(WIDTH / 2) - 8'(cut)) * period;
    start_base    <= centre - half_width + moved - 12'sd1;
  end

  // ---- Lines -------------------------------------------------------------
  // Line n of a frame starts ceil(n frame_clocks / lines) clocks into it, which
  // is line_phase lines-ths of a clock late. It is the clock longer if that is
  // less than the remainder of frame_clocks / lines; and the first line, which
  // is not late, leaves the second one late by lines less the remainder, or by
  // none if there is no remainder.
  logic        [19:0] line_phase = '0;
  logic         [8:0] phase_1 = '0;      // the second line's
  logic               long_line = 1'b0;
  logic        [11:0] t = '0;            // clocks since the line started
  logic               line_0 = 1'b1;
  logic signed  [9:0] row = -10'sd1;     // the picture line on it, if 0..239
  logic        [11:0] picture_t = '0;    // t in the clock before the picture

  wire  [19:0] line_phase_next = line_phase + 20'(lines);
  wire         last_clock = line_phase_next >= frame_clocks;
  wire         line_end = last_clock || frame_end;
  wire   [8:0] phase_start = 9'(line_phase_next - frame_clocks);
  wire   [8:0] phase_second = line_0 ? phase_start : phase_1;
  wire  [11:0] half_line = {1'b0, t[11:1]} + 12'(t[0]);
  wire signed [11:0] picture_start = start_base + $signed(half_line);

  always_ff @(posedge clk) begin
    t <= line_end ? 12'd0 : t + 12'd1;
    if (frame_end) begin
      line_phase <= '0;
      line_0     <= 1'b1;
      row        <= -10'sd1;
    end else if (last_clock) begin
      line_phase <= 20'(phase_start);
      phase_1    <= phase_second;
      long_line  <= (phase_second != '0) &&
                    ({1'b0, phase_start} + {1'b0, phase_second} < {1'b0, lines});
      line_0     <= 1'b0;
      row        <= line_0 ? 10'sd1 - $signed({5'd0, first_line}) : row + 10'sd1;
      if (line_0)
        picture_t <= picture_start[11] ? 12'd0 : $unsigned(picture_start);
    end else begin
      line_phase <= line_phase_next;
    end
  end

  // ---- Syncs -------------------------------------------------------------
  // VSync lasts three lines, from part-way along one to the same place in the
  // fourth.
  logic [5:0] vsync_wait = '0;           // lines until the first of them
  logic [2:0] vsync_left = '0;           // how many are left, this one included
  logic       vsync_n = 1'b1;
  wire        hsync_n = (t[11:8] != '0);
  wire        vsync_line = (vsync_left != '0);

  always_ff @(posedge clk) begin
    if (line_end) begin
      if (row == 10'(VSYNC_FROM - 1))
        vsync_wait <= vsync_wait_set;
      else if (vsync_wait != '0)
        vsync_wait <= vsync_wait - 6'd1;
      if (vsync_wait == 6'd1)
        vsync_left <= 3'd4;
      else if (vsync_line)
        vsync_left <= vsync_left - 3'd1;
    end
    if (t == (timing_60hz ? 12'(VSYNC_AT_60HZ - 1) : 12'(VSYNC_AT - 1)))
      vsync_n <= (vsync_left <= 3'd1);
  end

  // ---- The picture -------------------------------------------------------
  // Where a picture line starts in the ring.
  function automatic logic [12:0] ring_line(input logic [3:0] n);
    ring_line = {1'b0, n, 8'd0} + {3'd0, n, 6'd0};
  endfunction

  // Eight M10Ks; without max_depth, Quartus takes fifteen.
  (* ramstyle = "M10K, no_rw_check", max_depth = 2048 *)
  logic [14:0] ring [0:RING_LINES*WIDTH-1];
  logic        write_enable = 1'b0;
  logic [12:0] write_address = '0;
  logic [14:0] write_pixel = '0;
  logic [12:0] read_address = '0;
  logic [14:0] read_pixel = '0;

  always_ff @(posedge clk) begin
    write_enable  <= ce_pixel && (h_count < 10'(WIDTH)) && (v_count < 10'(HEIGHT));
    write_address <= ring_line(v_count[3:0]) + 13'(h_count);
    write_pixel   <= {r_in[7:3], g_in[7:3], b_in[7:3]};
  end

  always_ff @(posedge clk) begin
    if (write_enable)
      ring[write_address] <= write_pixel;
    read_pixel <= ring[read_address];
  end

  // The clocks the last pixel is held for MiSTer's OSD, worked out anew early in
  // every line. With all the pairs of OSD pixels taken off the picture's width,
  // less than one left means that an even number of whole ones fit, and the
  // last pixel makes up the next.
  wire   [2:0] osd_pixel = width_eighths[13:11];
  logic [11:0] osd_rest = '0;
  logic  [2:0] hold_last = '0;

  always_ff @(posedge clk) begin
    if (line_end)
      osd_rest <= 12'((width_eighths + 15'd3) >> 2);
    else if (osd_rest >= 12'({osd_pixel, 1'b0}))
      osd_rest <= osd_rest - 12'({osd_pixel, 1'b0});
    hold_last <= ((height == '0) || (osd_rest >= 12'(osd_pixel)))
                   ? 3'd0 : osd_pixel - osd_rest[2:0];
  end

  // An output pixel every P eighths of a clock, in and out of the picture, in
  // step with its left edge.
  logic       window = 1'b0;             // in the picture
  logic       pixel_start = 1'b0;        // first clock of an output pixel
  logic [7:0] pixel_phase = '0;
  logic [8:0] pixels_left = '0;
  wire        last_pixel = (pixels_left == '0);
  wire  [3:0] longer = last_pixel ? {1'b0, hold_last} + 4'(long_line) : 4'd0;
  wire  [7:0] pixel_eighths = {1'b0, period} + {1'b0, longer, 3'b000};
  wire  [7:0] pixel_phase_next = pixel_phase + 8'd8;
  wire        pixel_end = pixel_phase_next >= pixel_eighths;
  wire        picture_next = (t == picture_t);

  // From picture line 224 on, a line is this picture's only until VSync; before
  // that line, only once the last picture's VSync is over.
  wire        vsync_to_come = (vsync_wait != '0);
  wire        row_shown = (row >= 10'sd0) && (row < 10'(HEIGHT)) && !vsync_line &&
                          (vsync_to_come == (row >= 10'(VSYNC_FROM)));

  always_ff @(posedge clk) begin
    pixel_start <= picture_next || pixel_end;
    if (picture_next) begin
      pixel_phase  <= '0;
      window       <= row_shown;
      pixels_left  <= 9'(WIDTH - 1) - {4'd0, cut, 1'b0};
      read_address <= ring_line(row[3:0]) + 13'(cut);
    end else if (pixel_end) begin
      pixel_phase  <= pixel_phase_next - pixel_eighths;
      pixels_left  <= pixels_left - 9'd1;
      read_address <= read_address + 13'd1;
      if (last_pixel)
        window <= 1'b0;
    end else begin
      pixel_phase <= pixel_phase_next;
    end
    if (line_end)
      window <= 1'b0;                    // the rest would be in HSync
  end

  // ---- Outputs -----------------------------------------------------------
  // The ring's data is a clock behind its address, and the outputs are
  // registered.
  logic       ce_1 = 1'b0, hs_1 = 1'b1, vs_1 = 1'b1, de_1 = 1'b0;
  logic       ce_2 = 1'b0, hs_2 = 1'b1, vs_2 = 1'b1, de_2 = 1'b0;
  logic [7:0] r_2 = '0, g_2 = '0, b_2 = '0;
  logic       adjusted = 1'b0;

  always_ff @(posedge clk) begin
    ce_1 <= pixel_start;
    hs_1 <= hsync_n;
    vs_1 <= vsync_n;
    de_1 <= window && hsync_n;

    ce_2 <= ce_1;
    hs_2 <= hs_1;
    vs_2 <= vs_1;
    de_2 <= de_1;
    r_2  <= de_1 ? {read_pixel[14:10], read_pixel[14:12]} : 8'd0;
    g_2  <= de_1 ? {read_pixel[9:5], read_pixel[9:7]} : 8'd0;
    b_2  <= de_1 ? {read_pixel[4:0], read_pixel[4:2]} : 8'd0;

    // By now HSync is low on both sides of the choice.
    if (t == 12'd4)
      adjusted <= on;
  end

  assign ce_out      = adjusted ? ce_2 : ce_pixel;
  assign hsync_n_out = adjusted ? hs_2 : hsync_n_in;
  assign vsync_n_out = adjusted ? vs_2 : vsync_n_in;
  assign de_out      = adjusted ? de_2 : de_in;
  assign r_out       = adjusted ? r_2 : r_in;
  assign g_out       = adjusted ? g_2 : g_in;
  assign b_out       = adjusted ? b_2 : b_in;
endmodule

`default_nettype wire
