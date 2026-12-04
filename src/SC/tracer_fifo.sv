module tracer_fifo #(
    parameter int         DEPTH = 4,       // entries per FIFO, power of 2, >= 2
    parameter logic [3:0] DELIM = 4'hA     // frame start marker in Byte0[7:4]
)(
    input  logic        clk,
    input  logic        rst_ni,

    // input data
    input  logic [127:0] isr_regs_i,
    input  logic [7:0]   isr_push_i,

    // output data
    input  logic         tx_ongoing_i,
    output logic [7:0]   uart_data_o,
    output logic         uart_data_valid_o
);

    localparam int NF = 8;
    localparam int AW = $clog2(DEPTH);

    // ------------------------------------------------------------------
    // Rising edge detection on isr_push_i
    // ------------------------------------------------------------------
    logic [NF-1:0] push_rise_s;

    assign push_rise_s = isr_push_i;

    // ------------------------------------------------------------------
    // 8 small flip-flop based FIFOs (16-bit data + "loss after me" bit)
    // ------------------------------------------------------------------
    logic [15:0]  mem_r      [NF][DEPTH];
    logic         mem_lost_r [NF][DEPTH];   // data was dropped right after this entry
    logic [AW:0]  wptr_r     [NF];
    logic [AW:0]  rptr_r     [NF];
    logic [NF-1:0] empty_s, full_s, pop_s;

    for (genvar i = 0; i < NF; i++) begin : g_fifo
        assign empty_s[i] = (wptr_r[i] == rptr_r[i]);
        assign full_s[i]  = (wptr_r[i][AW-1:0] == rptr_r[i][AW-1:0]) &&
                          (wptr_r[i][AW]     != rptr_r[i][AW]);

        wire [AW-1:0] last_idx = wptr_r[i][AW-1:0] - 1'b1;   // newest entry

        always_ff @(posedge clk or negedge rst_ni) begin
            if (!rst_ni) begin
                wptr_r[i] <= '0;
                rptr_r[i] <= '0;
            end else begin
                if (push_rise_s[i] && !full_s[i]) wptr_r[i] <= wptr_r[i] + 1'b1;
                if (pop_s[i])                   rptr_r[i] <= rptr_r[i] + 1'b1;
            end
        end

        // Storage: no reset needed (saves area), validity is tracked by pointers
        always_ff @(posedge clk) begin
            if (push_rise_s[i]) begin
                if (!full_s[i]) begin
                    mem_r[i][wptr_r[i][AW-1:0]]      <= isr_regs_i[16*i +: 16];
                    mem_lost_r[i][wptr_r[i][AW-1:0]] <= 1'b0;
                end else begin
                    // FIFO full_s: new sample is dropped, remember the loss
                    mem_lost_r[i][last_idx] <= 1'b1;
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Round-robin selection: first non-empty_s FIFO after the last served one
    // ------------------------------------------------------------------
    logic [2:0] last_served_s;
    logic [2:0] sel_s;
    logic       found_s;

    always_comb begin
        found_s = 1'b0;
        sel_s   = last_served_s;
        for (int k = 1; k <= NF; k++) begin
            logic [2:0] idx;
            idx = last_served_s + 3'(k);          // wraps naturally mod 8
            if (!found_s && !empty_s[idx]) begin
                found_s = 1'b1;
                sel_s   = idx;
            end
        end
    end

    // ------------------------------------------------------------------
    // Frame sender
    //   Byte0 = {DELIM[3:0], lost, fifo_id[2:0]}
    //   Byte1 = data[15:8]
    //   Byte2 = data[7:0]
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {
        S_IDLE,       // pick next FIFO and latch a frame
        S_SEND,       // wait for UART free, pulse valid
        S_WAIT_BUSY,  // wait for UART to accept the byte (tx_ongoing_i rises)
        S_WAIT_DONE   // wait for UART to finish (tx_ongoing_i falls)
    } state_t;

    state_t     state;
    logic [1:0] byte_idx_r;
    logic [15:0] frame_data_r;
    logic        frame_lost_r;
    logic [2:0]  frame_id_r;

    // pop_s the selected FIFO when a frame is latched
    always_comb begin
        pop_s = '0;
        if (state == S_IDLE && found_s) pop_s[sel_s] = 1'b1;
    end

    always_ff @(posedge clk or negedge rst_ni) begin
        if (!rst_ni) begin
            state               <= S_IDLE;
            byte_idx_r            <= '0;
            last_served_s         <= 3'd7;   // so FIFO 0 gets first priority
            frame_data_r          <= '0;
            frame_lost_r          <= 1'b0;
            frame_id_r            <= '0;
            uart_data_o         <= '0;
            uart_data_valid_o   <= 1'b0;
        end else begin
            uart_data_valid_o   <= 1'b0;   // default: one-cycle pulse

            case (state)
                S_IDLE: begin
                    if (found_s) begin
                        frame_data_r  <= mem_r[sel_s][rptr_r[sel_s][AW-1:0]];
                        frame_lost_r  <= mem_lost_r[sel_s][rptr_r[sel_s][AW-1:0]];
                        frame_id_r    <= sel_s;
                        last_served_s <= sel_s;
                        byte_idx_r    <= '0;
                        state       <= S_SEND;
                    end
                end

                S_SEND: begin
                    if (!tx_ongoing_i) begin
                        case (byte_idx_r)
                            2'd0:    uart_data_o <= {DELIM, frame_lost_r, frame_id_r};
                            2'd1:    uart_data_o <= frame_data_r[15:8];
                            default: uart_data_o <= frame_data_r[7:0];
                        endcase
                        uart_data_valid_o <= 1'b1;
                        state               <= S_WAIT_BUSY;
                    end
                end

                S_WAIT_BUSY: begin
                    if (tx_ongoing_i) state <= S_WAIT_DONE;
                end

                S_WAIT_DONE: begin
                    if (!tx_ongoing_i) begin
                        if (byte_idx_r == 2'd2) begin
                            state <= S_IDLE;
                        end else begin
                            byte_idx_r <= byte_idx_r + 1'b1;
                            state    <= S_SEND;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end
    // Parameter sanity check

endmodule