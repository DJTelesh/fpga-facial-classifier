`timescale 1ns/1ps
`default_nettype none

// One CNN-C conv layer: 3x3 convolution (stride 1, zero padding 1) and 2x2 max-pool,
// with one MAC. Arithmetic: arithmetic_contract.md section 10.3.
//
// Built like dense_layer: one output at a time, bias first, then one product per
// cycle. The differences are which inputs a sum uses (a 3x3 window, across all input
// channels) and that each output takes 4 sums (its 2x2 pool block) and keeps the
// largest. The pooled sum leaves on `result` with `valid`; a requant block with this
// layer's M and S then makes the 0..127 activation, as for layer 1 in network.sv.
// Pooling the raw sums before requantizing is exact (contract 10.3).
//
// Feature maps are channel-major: element (c, y, x) of a C x H x H map is at index
// c*H*H + y*H + x. x_addr uses that for the input, out_idx for the output.
//   for co, Y, X                       (one output; out_idx counts 0, 1, 2, ...)
//     for p = 0..3, i = p[1], j = p[0] (the conv sum at row 2Y+i, column 2X+j)
//       sum = bias[co]
//       for ci, ky, kx:  sum += W[co][ci][ky][kx] * in[ci][2Y+i+ky-1][2X+j+kx-1]
//     result = the largest of the 4 sums (signed)
// An input position outside the map adds 0 (zero padding; for c1, 0 means pixel 128).
//
// Cycles per output: 4 * (9*C_IN + 3) + 1, i.e. per sum 1 (bias) + 9*C_IN (products)
// + 1 (last product lands) + 1 (compare into the max), and 1 to output.
module conv_layer #(
    DATA_WIDTH = 8,
    ACC_WIDTH  = 32,
    C_IN       = 8,       // input channels
    C_OUT      = 16,      // output channels (filters)
    H          = 24,      // input height = width, even; the output is H/2 x H/2
    W_FILE     = "test_vectors/fer3_cnnc/c2_w.hex",
    B_FILE     = "test_vectors/fer3_cnnc/c2_b.hex"
) (
    input  logic                         clk,
    input  logic                         rst_n,
    input  logic                         start,
    // The input map lives outside (a RAM). x_data must be the word at x_addr ONE
    // cycle later, like weight_rom and ram.
    input  logic signed [DATA_WIDTH-1:0] x_data,

    output logic [$clog2(C_IN*H*H)-1:0]          x_addr,
    output logic                                 valid,    // result is a pooled sum
    output logic [$clog2(C_OUT*(H/2)*(H/2))-1:0] out_idx,  // its place in the output map
    output logic signed [ACC_WIDTH-1:0]          result,
    output logic                                 done
);
    localparam int HO    = H / 2;                       // output height = width
    localparam int K     = 9 * C_IN;                    // products per conv sum
    localparam int N_W   = C_OUT * K;                   // weights
    localparam int N_OUT = C_OUT * HO * HO;             // outputs
    localparam int XAW   = $clog2(C_IN * H * H);        // x_addr width
    localparam int CIW   = (C_IN > 1) ? $clog2(C_IN) : 1;

    // ---- loop counters ----
    logic [$clog2(C_OUT)-1:0] co;                       // output channel
    logic [$clog2(HO)-1:0]    oy, ox;                   // output position Y, X
    logic [1:0]               p;                        // sum in the 2x2 block: i = p[1], j = p[0]
    logic [CIW-1:0]           ci;                       // input channel
    logic [1:0]               ky, kx;                   // place in the 3x3 window
    logic [$clog2(N_W)-1:0]   w_addr;                   // weight of the current product
    logic [$clog2(N_W)-1:0]   w_base;                   // co * K: first weight of filter co
    logic [$clog2(N_OUT)-1:0] o;                        // outputs done so far = out_idx

    logic mac_en_req, mac_lb_req;
    logic mac_en,     mac_lb;
    logic last_term;                                    // ci, ky, kx at their last values
    logic last_out;                                     // co, Y, X at their last values

    logic signed [ACC_WIDTH-1:0] acc;                   // the MAC's sum
    logic signed [ACC_WIDTH-1:0] best;                  // largest sum of this 2x2 block so far

    assign out_idx = o;
    assign result  = best;
    assign last_term = (ci == C_IN - 1) && (ky == 2'd2) && (kx == 2'd2);
    assign last_out  = (co == C_OUT - 1) && (oy == HO - 1) && (ox == HO - 1);

    typedef enum logic [2:0] {
        IDLE,
        LOAD_BIAS,
        ACCUMULATE,
        STALL,
        POOL,
        OUTPUT,
        DONE
    } state_t;
    state_t current_state, next_state;

    // ---- input address of the current product, and zero padding ----
    // row / col run from -1 to H: one step outside the map on each side.
    int  row, col, addr;
    logic pad, pad_d;                                   // outside the map (pad_d: one cycle later)

    always_comb begin
        row  = 2 * int'(oy) + int'(p[1]) + int'(ky) - 1;
        col  = 2 * int'(ox) + int'(p[0]) + int'(kx) - 1;
        pad  = (row < 0) || (row >= H) || (col < 0) || (col >= H);
        addr = int'(ci) * H * H + row * H + col;
        x_addr = pad ? '0 : addr[XAW-1:0];              // any address will do when padding
    end

    // ---- counters ----
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            current_state <= IDLE;
            co     <= 0;
            oy     <= 0;
            ox     <= 0;
            p      <= 0;
            ci     <= 0;
            ky     <= 0;
            kx     <= 0;
            w_addr <= 0;
            w_base <= 0;
            o      <= 0;
            best   <= 0;
            mac_en <= 0;
            mac_lb <= 0;
            pad_d  <= 0;
        end else begin
            current_state <= next_state;
            mac_en        <= mac_en_req;
            mac_lb        <= mac_lb_req;
            pad_d         <= pad;                       // lines up with x_data
            case (current_state)
                IDLE: begin
                    co     <= 0;
                    oy     <= 0;
                    ox     <= 0;
                    p      <= 0;
                    w_base <= 0;
                    o      <= 0;
                end
                LOAD_BIAS: begin                        // a new sum: restart the window
                    ci     <= 0;
                    ky     <= 0;
                    kx     <= 0;
                    w_addr <= w_base;
                end
                ACCUMULATE: begin                       // next product: kx, then ky, then ci
                    w_addr <= w_addr + 1'b1;
                    if (kx == 2'd2) begin
                        kx <= 0;
                        if (ky == 2'd2) begin
                            ky <= 0;
                            ci <= ci + 1'b1;
                        end else begin
                            ky <= ky + 1'b1;
                        end
                    end else begin
                        kx <= kx + 1'b1;
                    end
                end
                POOL: begin                             // the sum is complete: keep the largest
                    if (p == 2'd0 || acc > best)
                        best <= acc;
                    p <= p + 1'b1;                      // 3 -> 0 for the next output
                end
                OUTPUT: begin                           // next output: X, then Y, then co
                    o <= o + 1'b1;
                    if (ox == HO - 1) begin
                        ox <= 0;
                        if (oy == HO - 1) begin
                            oy     <= 0;
                            co     <= co + 1'b1;
                            w_base <= w_base + K;
                        end else begin
                            oy <= oy + 1'b1;
                        end
                    end else begin
                        ox <= ox + 1'b1;
                    end
                end
                default: ;
            endcase
        end
    end

    // ---- MAC and weight memories ----
    logic signed [DATA_WIDTH-1:0] w_data;
    logic signed [DATA_WIDTH-1:0] x_mac;                // the input, or 0 outside the map
    logic signed [ACC_WIDTH-1:0]  b_data;

    assign x_mac = pad_d ? '0 : x_data;

    mac_unit #(.DATA_WIDTH(DATA_WIDTH), .ACC_WIDTH(ACC_WIDTH)) mac (
        .clk(clk), .rst_n(rst_n),
        .en(mac_en), .lb(mac_lb),
        .w(w_data), .x(x_mac), .bias(b_data),
        .acc(acc)
    );

    weight_rom #(.DATA_WIDTH(DATA_WIDTH), .DEPTH(N_W), .INIT_FILE(W_FILE)) w_rom (
        .clk(clk), .addr(w_addr), .data(w_data));

    weight_rom #(.DATA_WIDTH(ACC_WIDTH), .DEPTH(C_OUT), .INIT_FILE(B_FILE)) b_rom (
        .clk(clk), .addr(co), .data(b_data));

    // ---- next state ----
    always_comb begin
        next_state = current_state;
        mac_en_req = 0;
        mac_lb_req = 0;
        valid      = 0;
        done       = 0;
        case (current_state)
            IDLE: begin
                if (start)
                    next_state = LOAD_BIAS;
            end
            LOAD_BIAS: begin                            // bias into the MAC next cycle
                mac_en_req = 1;
                mac_lb_req = 1;
                next_state = ACCUMULATE;
            end
            ACCUMULATE: begin                           // one product per cycle
                mac_en_req = 1;
                if (last_term)
                    next_state = STALL;
            end
            STALL: begin                                // the last product lands in acc
                next_state = POOL;
            end
            POOL: begin                                 // after the 4th sum, output
                if (p == 2'd3)
                    next_state = OUTPUT;
                else
                    next_state = LOAD_BIAS;
            end
            OUTPUT: begin                               // best is the pooled sum
                valid = 1;
                if (last_out)
                    next_state = DONE;
                else
                    next_state = LOAD_BIAS;
            end
            DONE: begin
                done       = 1;
                next_state = IDLE;
            end
            default: next_state = IDLE;
        endcase
    end

endmodule

`default_nettype wire
