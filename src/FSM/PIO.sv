

module PIO #(
    parameter int NumGPIOS = 8
) (
    // Clock and reset
    input  logic clk,
    input  logic rst_ni,

    // Registers
    input  logic [7:0]  update_osr_i,
    input  logic [15:0] osr0,
    input  logic [15:0] osr1,
    input  logic [15:0] osr2,
    input  logic [15:0] osr3,
    input  logic [15:0] osr4,
    input  logic [15:0] osr5,
    input  logic [15:0] osr6,
    input  logic [15:0] osr7,

    output logic [15:0] isr0,
    output logic [15:0] isr1,
    output logic [15:0] isr2,
    output logic [15:0] isr3,
    output logic [15:0] isr4,
    output logic [15:0] isr5,
    output logic [15:0] isr6,
    output logic [15:0] isr7,

    input logic [7:0]  conf0_i,
    input logic [55:0] isr_configs_i,
    input logic [7:0] isr_shift_on_mov_i,
    input logic [7:0] isr_cpu_clear_i,
    input logic [7:0] isr_cpu_push_i,

    // I/O
    input  wire  [NumGPIOS-1:0] gpio_i,
    output logic [NumGPIOS-1:0] gpio_io_2r,
    output logic [NumGPIOS-1:0] gpio_oe,
    output logic [NumGPIOS-1:0] gpio_o,

    // ISR status
    output logic [7:0] isr_full_o
);

    localparam logic [1:0] SHIFT_NONE  = 2'b00;
    localparam logic [1:0] SHIFT_CLOCK = 2'b01;
    localparam logic [1:0] SHIFT_EVENT = 2'b10;
    localparam logic [1:0] SHIFT_MOV   = 2'b11;

    localparam logic [1:0] EVENT_RISING  = 2'b00;
    localparam logic [1:0] EVENT_FALLING = 2'b01;
    localparam logic [1:0] EVENT_HIGH    = 2'b10;
    localparam logic [1:0] EVENT_LOW     = 2'b11;


    logic [6:0] isr_configs_flat_s [0:7];

    always_comb begin
        for (int j = 0; j < 8; j++) begin
            isr_configs_flat_s[j] = isr_configs_i[j*7 +:7];
        end
    end

    logic [7:0] gpio_io_r;
    logic [7:0] gpio_io;

    logic [7:0] gpio_out;
    logic [7:0] gpio_out_r;
    logic [7:0] gpio_out_2r;

    assign gpio_oe = ~conf0_i[7:0];
    assign gpio_o  = gpio_out_2r;
    // GPIO output
    genvar k;
    generate
        for (k = 0; k < 8; k++) begin
            assign gpio_io[k] =
                gpio_oe[k] ? gpio_out_2r[k] : gpio_i[k];
        end
    endgenerate

    // 2-flop synchronizer for GPIO
    always_ff @(posedge clk) begin
        gpio_out_r <= gpio_out;
        gpio_out_2r <= gpio_out_r;

        gpio_io_r  <= gpio_io;
        gpio_io_2r <= gpio_io_r;
    end

    // ------------------------------------------------------------
    // Internal registers
    // ------------------------------------------------------------

    // Working copy of OSR.
    // This is the register that actually gets shifted.
    logic [15:0] osr0_shadow_r;
    logic [15:0] osr1_shadow_r;
    logic [15:0] osr2_shadow_r;
    logic [15:0] osr3_shadow_r;
    logic [15:0] osr4_shadow_r;
    logic [15:0] osr5_shadow_r;
    logic [15:0] osr6_shadow_r;
    logic [15:0] osr7_shadow_r;

    // Number of valid bits currently stored in ISR.
    logic [7:0]  gpio_io_d;
    logic [15:0] isr_r [8];
    logic [3:0]  isr_counter_r [8];

    assign isr0 = isr_r[0];
    assign isr1 = isr_r[1];
    assign isr2 = isr_r[2];
    assign isr3 = isr_r[3];
    assign isr4 = isr_r[4];
    assign isr5 = isr_r[5];
    assign isr6 = isr_r[6];
    assign isr7 = isr_r[7];
    // ------------------------------------------------------------
    // GPIO output mux
    // ------------------------------------------------------------

    always @(*) begin
        gpio_out[0] = osr0_shadow_r[0];
        gpio_out[1] = osr1_shadow_r[0];
        gpio_out[2] = osr2_shadow_r[0];
        gpio_out[3] = osr3_shadow_r[0];
        gpio_out[4] = osr4_shadow_r[0];
        gpio_out[5] = osr5_shadow_r[0];
        gpio_out[6] = osr6_shadow_r[0];
        gpio_out[7] = osr7_shadow_r[0];
    end


    // -----------------------------------------------------------
    // Logic for always full combinatorial to be faster
    // -----------------------------------------------------------
    logic [7:0] isr_full_r;
    always_ff @(posedge clk or negedge rst_ni) begin
        if (!rst_ni) begin
            isr_full_o  <= 8'h00;
            isr_full_r  <= 8'h00;
        end
        else begin
            for (int j = 0; j < 8; j++) begin
                if (isr_counter_r[j] == 4'hf && isr_full_r[j] == 1'b0) begin 
                    isr_full_r[j] <= 1'b1;
                end
                else begin
                    isr_full_r[j] <= 1'b0;
                end
            end
            isr_full_o <= isr_full_r | isr_cpu_push_i;
        end
    end
 
    // ------------------------------------------------------------
    // Sequential logic output
    // ------------------------------------------------------------

    always_ff @(posedge clk or negedge rst_ni) begin

        if (!rst_ni) begin

            // Synchronize our copies with the externally visible OSR.
            osr0_shadow_r <= 16'h0000;
            osr1_shadow_r <= 16'h0000;
            osr2_shadow_r <= 16'h0000;
            osr3_shadow_r <= 16'h0000;
            osr4_shadow_r <= 16'h0000;
            osr5_shadow_r <= 16'h0000;
            osr6_shadow_r <= 16'h0000;
            osr7_shadow_r <= 16'h0000;

        end
        else begin

            // ----------------------------------------------------
            // Detect an OSR update
            // ----------------------------------------------------
            //
            // If software/hardware has changed OSR since the
            // previous clock, reload the shadow.
            //
            if (update_osr_i[0])
                osr0_shadow_r <= osr0;
            else
                osr0_shadow_r <= {osr0_shadow_r[0], osr0_shadow_r[15:1]};

            if (update_osr_i[1])
                osr1_shadow_r <= osr1;
            else 
                osr1_shadow_r <= {osr1_shadow_r[0], osr1_shadow_r[15:1]};

            if (update_osr_i[2])
                osr2_shadow_r <= osr2;
            else
                osr2_shadow_r <= {osr2_shadow_r[0], osr2_shadow_r[15:1]};

            if (update_osr_i[3])
                osr3_shadow_r <= osr3;
            else 
                osr3_shadow_r <= {osr3_shadow_r[0], osr3_shadow_r[15:1]};

            if (update_osr_i[4])
                osr4_shadow_r <= osr4;
            else
                osr4_shadow_r <= {osr4_shadow_r[0], osr4_shadow_r[15:1]};

            if (update_osr_i[5])
                osr5_shadow_r <= osr5;
            else
                osr5_shadow_r <= {osr5_shadow_r[0], osr5_shadow_r[15:1]};

            if (update_osr_i[6])
                osr6_shadow_r <= osr6;
            else
                osr6_shadow_r <= {osr6_shadow_r[0], osr6_shadow_r[15:1]};

            if (update_osr_i[7])
                osr7_shadow_r <= osr7;
            else
                osr7_shadow_r <= {osr7_shadow_r[0], osr7_shadow_r[15:1]};

        end

    end



    // ------------------------------------------------------------
    // Sequential logic input
    // ------------------------------------------------------------
always_ff @(posedge clk or negedge rst_ni) begin

    if (!rst_ni) begin

        // Reset ISR shift registers
        for (int i = 0; i < 8; i++) begin
            isr_r[i] <= 16'h0000;
            isr_counter_r[i] <= 4'h00;
        end

        // Previous GPIO state, used for edge detection
        gpio_io_d <= 8'h00;

    end
    else begin

        // Store current GPIO state for use during the next clock
        gpio_io_d <= gpio_io_2r;

        // Process all ISR registers
        for (int i = 0; i < 8; i++) begin


            case (isr_configs_flat_s[i][1:0])

                // ------------------------------------------------
                // No shift
                // ------------------------------------------------
                SHIFT_NONE: begin
                    // Nothing to do
                end


                // ------------------------------------------------
                // Shift on every clock
                // ------------------------------------------------
                SHIFT_CLOCK: begin

                    isr_r[i] <= {
                        isr_r[i][14:0],
                        gpio_io_d[isr_configs_flat_s[i][6:4]]
                    };
                    isr_counter_r[i] <= isr_counter_r[i] + 1;

                end

                // ------------------------------------------------
                // Shift on event
                // ------------------------------------------------
                SHIFT_EVENT: begin

                    case (isr_configs_flat_s[i][3:2])

                        // ----------------------------------------
                        // Rising edge
                        // ----------------------------------------
                        EVENT_RISING: begin

                            if (gpio_io_2r[isr_configs_flat_s[i][6:4]] &&
                                !gpio_io_d[isr_configs_flat_s[i][6:4]]) begin

                                isr_r[i] <= {
                                    isr_r[i][14:0],
                                    gpio_io_d[i]
                                };
                                isr_counter_r[i] <= isr_counter_r[i] + 1;

                            end

                        end


                        // ----------------------------------------
                        // Falling edge
                        // ----------------------------------------
                        EVENT_FALLING: begin

                            if (!gpio_io_2r[isr_configs_flat_s[i][6:4]] &&
                                gpio_io_d[isr_configs_flat_s[i][6:4]]) begin

                                isr_r[i] <= {
                                    isr_r[i][14:0],
                                    gpio_io_d[i]
                                };
                                isr_counter_r[i] <= isr_counter_r[i] + 1;

                            end

                        end


                        // ----------------------------------------
                        // Level high
                        // ----------------------------------------
                        EVENT_HIGH: begin

                            if (gpio_io_2r[isr_configs_flat_s[i][6:4]]) begin

                                isr_r[i] <= {
                                    isr_r[i][14:0],
                                    gpio_io_d[i]
                                };
                                isr_counter_r[i] <= isr_counter_r[i] + 1;

                            end

                        end


                        // ----------------------------------------
                        // Level low
                        // ----------------------------------------
                        EVENT_LOW: begin

                            if (!gpio_io_2r[isr_configs_flat_s[i][6:4]]) begin

                                isr_r[i] <= {
                                    isr_r[i][14:0],
                                    gpio_io_d[i]
                                };
                                isr_counter_r[i] <= isr_counter_r[i] + 1;

                            end

                        end


                        default: begin
                            // Reserved event type
                        end

                    endcase

                end

                SHIFT_MOV: begin
                    // TODO
                    if (isr_shift_on_mov_i[i]) begin
                        isr_r[i] <= {
                            isr_r[i][14:0],
                            gpio_io_d[i]
                        };
                        isr_counter_r[i] <= isr_counter_r[i] + 1;
                    end 

                end

                default: begin
                    // Reserved shift mode
                end

            endcase

            if(isr_cpu_clear_i[i]) begin
                isr_r[i] <= 16'h0000;
            end
        end
    end
end


endmodule