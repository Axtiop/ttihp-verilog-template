module CONTROL_HSPIO (
    // Clock and reset
    input  logic clk,
    input  logic rst_ni,

    // Write interface
    input  logic        wr_mem_i,
    input  logic        wr_byte_en_i,
    input  logic [7:0]  wr_addr_i,
    input  logic [7:0]  wr_data_i,

    // Transfer Enable
    input logic transfer_data_out_i,
    input logic [7:0] hspio_add_start_i,
    input logic [7:0] hspio_add_end_i,

    // Input interfaces
    input logic clk_in1,

    // Output interfaces
    input logic clk_out1_en,
    input logic clk_out1_pol,

    output logic clk_out1,

    // GPIOs
    output logic [3:0] gpio_o
);


    logic [7:0] data_addr_s;
    logic data_read_s;
    logic [63:0] data1_s;
    logic [63:0] data2_s;
    logic sram_buffer_sel_s;


 // IHP RAM MACRO of sixe 256x16.
   SRAM_HSPIO u_SRAM_HSPIO(
    // Clock and reset
    .clk      (clk),
    .rst_ni   (rst_ni),

    // Write interface
    .wr_mem_i     (wr_mem_i),
    .wr_byte_en_i (wr_byte_en_i),
    .wr_addr_i    (wr_addr_i),
    .wr_data_i    (wr_data_i),

    // Read interface
    .data_read_i    (data_read_s),
    .data_addr_i    (data_addr_s),
    .data_out1_o    (data1_s),
    .data_out2_o    (data2_s),
    .sram_buffer_sel_o (sram_buffer_sel_s)
);

   HSPIO u_HSPIO (
    .clk_in1      (clk_in1),
    .rst_ni       (rst_ni),

    // Registers
    .transfer_data_out_i (transfer_data_out_i),
    .hspio_add_start_i   (hspio_add_start_i),
    .hspio_add_end_i (hspio_add_end_i),
    .data_in1_i      (data1_s),
    .data_in2_i      (data2_s),
    .data_addr_o   (data_addr_s),
    .data_read_o   (data_read_s),
    .sram_buffer_sel_o (sram_buffer_sel_s),

    // I/O
    .clk_out1_en    (clk_out1_en),
    .clk_out1_pol   (clk_out1_pol),
    .clk_out1       (clk_out1),

    .gpio_o       (gpio_o)
);

endmodule