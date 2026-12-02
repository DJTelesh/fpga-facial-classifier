`timescale 1ns/1ps
`default_nettype none

module dense_layer #(
    DATA_WIDTH = 8,
    ACC_WIDTH  = 32,
    N_IN       = 2304,
    N_OUT      = 64,
    W_FILE     = "test_vectors/w1.hex",
    B_FILE     = "test_vectors/b1.hex"
) (
    input  logic                        clk,
    input  logic                        rst_n,
    input  logic                        start,
    // The inputs come from outside (a ROM for layer 1, the h RAM for layer 2).
    // x_data must be the word at x_addr ONE cycle later, like weight_rom and ram.
    input  logic signed [DATA_WIDTH-1:0] x_data,

    output logic [$clog2(N_IN)-1:0]     x_addr,
    output logic                        valid,
    output logic [$clog2(N_OUT)-1:0]    neuroIDX,
    output logic signed [ACC_WIDTH-1:0] result,
    output logic                        done
);
    logic [$clog2(N_OUT)-1:0]      n;
    logic [$clog2(N_IN)-1:0]       i;
    logic [$clog2(N_IN*N_OUT)-1:0] w_addr;

    logic mac_en_req, mac_lb_req;
    logic mac_en,     mac_lb;

    assign neuroIDX = n;
    assign x_addr   = i;

    typedef enum logic [2:0] {
        IDLE,
        LOAD_BIAS,
        ACCUMULATE,
        STALL,
        OUTPUT,
        DONE
    } state_t;
    state_t current_state, next_state;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            current_state <= IDLE;
            i             <= 0;
            n             <= 0;
            w_addr        <= 0;
            mac_en        <= 0;
            mac_lb        <= 0;
        end else begin
            current_state <= next_state;
            mac_en        <= mac_en_req;
            mac_lb        <= mac_lb_req;
            if (current_state == LOAD_BIAS) begin
                i <= 0;
            end
            if (current_state == IDLE) begin
                i      <= 0;
                n      <= 0;
                w_addr <= 0;
            end
            if (current_state == ACCUMULATE) begin
                i      <= i + 1;
                w_addr <= w_addr + 1;
            end
            if (current_state == OUTPUT) begin
                n <= n + 1;
            end
        end
    end

    logic signed [DATA_WIDTH-1:0] w_data;
    logic signed [ACC_WIDTH-1:0]  b_data;

    mac_unit #(.DATA_WIDTH(DATA_WIDTH), .ACC_WIDTH(ACC_WIDTH)) mac (
        .clk(clk), .rst_n(rst_n),
        .en(mac_en), .lb(mac_lb),
        .w(w_data), .x(x_data), .bias(b_data),
        .acc(result)
    );

    weight_rom #(.DATA_WIDTH(DATA_WIDTH), .DEPTH(N_IN*N_OUT), .INIT_FILE(W_FILE)) w_rom (
        .clk(clk), .addr(w_addr), .data(w_data));

    weight_rom #(.DATA_WIDTH(ACC_WIDTH), .DEPTH(N_OUT), .INIT_FILE(B_FILE)) b_rom (
        .clk(clk), .addr(n), .data(b_data));

    always_comb begin
        next_state = current_state;
        mac_en_req = 0;
        mac_lb_req = 0;
        valid      = 0;
        done       = 0;
        case(current_state)
            IDLE: begin
                if(start) begin
                    next_state = LOAD_BIAS;
                end
            end
            LOAD_BIAS: begin
                mac_en_req = 1;
                mac_lb_req = 1;
                next_state = ACCUMULATE;
            end
            ACCUMULATE: begin
                mac_en_req = 1;
                mac_lb_req = 0;
                if (i == N_IN-1) begin
                    next_state = STALL;
                end
            end
            STALL: begin
                next_state = OUTPUT;
            end
            OUTPUT: begin
                valid = 1;
                if (n < N_OUT-1) begin
                    next_state = LOAD_BIAS;
                end else if (n == N_OUT-1) begin
                    next_state = DONE;
                end
            end
            DONE: begin
                done = 1;
                next_state = IDLE;
            end
            default: next_state = IDLE;
        endcase
    end

endmodule