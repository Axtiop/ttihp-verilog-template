module uart #(
    parameter int CLK_FREQ  = 50_000_000,
    parameter int BAUD_RATE = 460_800
) (
    input  logic       clk,
    input  logic       rst_ni,

    input  logic       rx_i,
    output logic       tx_o,
    output logic       tx_ongoing_o,
    input  logic [7:0] uart_data_i,
    input  logic       uart_data_valid_i,
    output logic [7:0] uart_data_o,
    output logic       uart_data_valid_o
);

    localparam int CLKS_PER_BIT = CLK_FREQ / BAUD_RATE;
    localparam int HALF_BIT     = CLKS_PER_BIT / 2;
    localparam int COUNT_WIDTH  = (CLKS_PER_BIT > 1) ? $clog2(CLKS_PER_BIT) : 1;

    // ============================================================
    // RX
    // ============================================================

    typedef enum logic [1:0] {
        RX_IDLE,
        RX_START,
        RX_DATA,
        RX_STOP
    } rx_state_t;

    rx_state_t rx_state;

    logic [COUNT_WIDTH-1:0] rx_clk_count_r;
    logic [2:0]             rx_bit_count_r;
    logic [7:0]             rx_data_r;

    always_ff @(posedge clk or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_state        <= RX_IDLE;
            rx_clk_count_r    <= '0;
            rx_bit_count_r    <= '0;
            rx_data_r         <= '0;
            uart_data_o       <= '0;
            uart_data_valid_o <= 1'b0;
        end else begin
            // One-clock pulse
            uart_data_valid_o <= 1'b0;

            case (rx_state)

                RX_IDLE: begin
                    rx_clk_count_r <= '0;
                    rx_bit_count_r <= '0;

                    if (!rx_i) begin
                        rx_state <= RX_START;
                    end
                end

                RX_START: begin
                    // Sample in the middle of the start bit
                    if (rx_clk_count_r == COUNT_WIDTH'(HALF_BIT - 1)) begin
                        rx_clk_count_r <= '0;

                        if (!rx_i) begin
                            rx_state     <= RX_DATA;
                            rx_bit_count_r <= '0;
                        end else begin
                            rx_state <= RX_IDLE;
                        end
                    end else begin
                        rx_clk_count_r <= rx_clk_count_r + 1'b1;
                    end
                end

                RX_DATA: begin
                    // Sample each data bit
                    if (rx_clk_count_r == COUNT_WIDTH'(CLKS_PER_BIT - 1)) begin
                        rx_clk_count_r        <= '0;
                        rx_data_r[rx_bit_count_r] <= rx_i;

                        if (rx_bit_count_r == 3'd7) begin
                            rx_state <= RX_STOP;
                        end else begin
                            rx_bit_count_r <= rx_bit_count_r + 1'b1;
                        end
                    end else begin
                        rx_clk_count_r <= rx_clk_count_r + 1'b1;
                    end
                end

                RX_STOP: begin
                    if (rx_clk_count_r == COUNT_WIDTH'(CLKS_PER_BIT - 1)) begin
                        rx_clk_count_r <= '0;
                        rx_state     <= RX_IDLE;

                        uart_data_o       <= rx_data_r;
                        uart_data_valid_o <= 1'b1;
                    end else begin
                        rx_clk_count_r <= rx_clk_count_r + 1'b1;
                    end
                end

                default: begin
                    rx_state <= RX_IDLE;
                end

            endcase
        end
    end

    // ============================================================
    // TX
    // ============================================================

    typedef enum logic [1:0] {
        TX_IDLE,
        TX_START,
        TX_DATA,
        TX_STOP
    } tx_state_t;

    tx_state_t tx_state;

    logic [COUNT_WIDTH-1:0] tx_clk_count_r;
    logic [2:0]             tx_bit_count_r;
    logic [7:0]             tx_data_r;

    always_ff @(posedge clk or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_state     <= TX_IDLE;
            tx_clk_count_r <= '0;
            tx_bit_count_r <= '0;
            tx_data_r      <= '0;
            tx_o         <= 1'b1;
            tx_ongoing_o   <= 1'b0;
        end else begin
            case (tx_state)

                TX_IDLE: begin
                    tx_o         <= 1'b1;
                    tx_clk_count_r <= '0;
                    tx_bit_count_r <= '0;
                    tx_ongoing_o   <= 1'b0;
                    // Accept data only when the transmitter is idle.
                    // Valid pulses during transmission are ignored.
                    if (uart_data_valid_i) begin
                        tx_data_r    <= uart_data_i;
                        tx_o       <= 1'b0;
                        tx_state   <= TX_START;
                        tx_ongoing_o <= 1'b1;
                    end
                end

                TX_START: begin
                    // Hold start bit for one bit period
                    if (tx_clk_count_r == COUNT_WIDTH'(CLKS_PER_BIT - 1)) begin
                        tx_clk_count_r  <= '0;
                        tx_o          <= tx_data_r[0];
                        tx_state      <= TX_DATA;
                        tx_bit_count_r  <= '0;
                    end else begin
                        tx_clk_count_r <= tx_clk_count_r + 1'b1;
                    end
                end

                TX_DATA: begin
                    // Hold each data bit for one bit period
                    if (tx_clk_count_r == COUNT_WIDTH'(CLKS_PER_BIT - 1)) begin
                        tx_clk_count_r <= '0;

                        if (tx_bit_count_r == 3'd7) begin
                            tx_o      <= 1'b1;
                            tx_state  <= TX_STOP;
                        end else begin
                            tx_bit_count_r <= tx_bit_count_r + 1'b1;
                            tx_o         <= tx_data_r[tx_bit_count_r + 1'b1];
                        end
                    end else begin
                        tx_clk_count_r <= tx_clk_count_r + 1'b1;
                    end
                end

                TX_STOP: begin
                    // Hold stop bit for one bit period
                    if (tx_clk_count_r == COUNT_WIDTH'(CLKS_PER_BIT - 1)) begin
                        tx_clk_count_r <= '0;
                        tx_state     <= TX_IDLE;
                    end else begin
                        tx_clk_count_r <= tx_clk_count_r + 1'b1;
                    end
                end

                default: begin
                    tx_state <= TX_IDLE;
                    tx_o     <= 1'b1;
                end

            endcase
        end
    end

endmodule