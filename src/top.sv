module top #(
    parameter int unsigned NumGPIOS = 8
) (
    // Clock and reset
    input  logic clk,
    input  logic rst_ni,

    // UART communication (SW loader and debugger)
    input  logic rx,
    output logic tx,

    // INOUT I/Os
    input  wire [NumGPIOS-1:0] gpio_i,
    output wire [NumGPIOS-1:0] gpio_oe,
    output wire [NumGPIOS-1:0] gpio_o,

    // HSPIO I/Os
    input  wire       clk_in1,
    output wire [4:0] hspio_gpio_o,

    // Error modes
    input  wire [1:0] error_modes_i,

    // Debug signal
    output wire       debug_o
);

    // UART data
    logic [7:0]  data_out_s;
    logic        data_valid_s;

    // Boot status
    logic        boot_finished_s;

    // Number of received words, saturating at 511
    logic [8:0]  word_count_s;
    logic        imem_load_s;
    logic        dmem_load_s;

    // ISR traces
    logic [127:0] isr_regs_s;
    logic [7:0]   isr_push_s;

    // Error modes signals
    logic [7:0] gpio_o_in;
    logic [7:0] and_mask_s, or_mask_s, xor_mask_s;
    logic [7:0] mask_s;
    logic [7:0] rpc_trigger_s, current_rpc_s, level_s;
    logic [3:0] jitter_count_s;
    logic       en_error_injection_s;

    // Error mode data
    logic [4:0] error_inject_addr_s;
    logic [7:0] error_inject_data_s;
    logic error_inject_valid_s;

    // Debug signals
    logic [7:0]   addr_debug_s;
    logic [255:0] debug_s;
    logic uart_error_debug_s;

    SC u_SC (
        .clk   (clk),
        .rst_ni(rst_ni),

        .rx_i (rx),
        .tx_o (tx),

        .data_out_o   (data_out_s),
        .data_valid_o (data_valid_s),

        .boot_finished_o (boot_finished_s),
        .word_count_o    (word_count_s),

        .imem_load_o (imem_load_s),
        .dmem_load_o (dmem_load_s),

        .isr_regs_i   (isr_regs_s),
        .isr_push_i   (isr_push_s),

        .error_inject_addr_o  (error_inject_addr_s),
        .error_inject_data_o  (error_inject_data_s),
        .error_inject_valid_o (error_inject_valid_s),

        .uart_error_debug_o (uart_error_debug_s),
        .addr_debug_o       (addr_debug_s)

    );
    
    // ------------------------------------------------------------------------
    // FSM
    // ------------------------------------------------------------------------
    FSM uFSM (
        .clk     (clk),
        .rst_ni  (rst_ni),

        // INOUT GPIOs
        .gpio_i  (gpio_i),
        .gpio_oe (gpio_oe),
        .gpio_o  (gpio_o_in),

        // HSPIO 
        .clk_in1 (clk_in1),
        .hspio_gpio_o (hspio_gpio_o),
        
        // Boot data
        .data_out_i   (data_out_s),
        .data_valid_i (data_valid_s),
        .boot_finished_i (boot_finished_s),
        .word_count_i    (word_count_s),
        .imem_load_i     (imem_load_s),
        .dmem_load_i     (dmem_load_s),

        // Traces out
        .isr_regs_o   (isr_regs_s),
        .isr_push_o   (isr_push_s),

        // Error modes
        .and_mask_o (and_mask_s),
        .or_mask_o  (or_mask_s),
        .xor_mask_o (xor_mask_s),
        .mask_o        (mask_s),           // bit-select for modes 01..11 (1 = affected)
        .rpc_trigger_o (rpc_trigger_s),    // RPC value that triggers injection
        .current_rpc_o (current_rpc_s),    // current RPC
        .level_o       (level_s),                // forced value (mode 01), corruption probability /256 (mode 11)
        .jitter_count_o       (jitter_count_s),  // delay in cycles (mode 10), burst length-1 (mode 11)
        .en_error_injection_o (en_error_injection_s),

        // Error injection data
        .error_inject_addr_i  (error_inject_addr_s),
        .error_inject_data_i  (error_inject_data_s),
        .error_inject_valid_i (error_inject_valid_s)
    );

    error_injection uerror_injection (

        .clk (clk),
        .rst_ni (rst_ni),

        // Enable the error injection
        .en_error_injection_i (en_error_injection_s),

        // Error modes
        .and_mask_i (and_mask_s),
        .or_mask_i  (or_mask_s),
        .xor_mask_i (xor_mask_s),
        .mask_i         (mask_s),           // bit-select for modes 01..11 (1 = affected)
        .rpc_trigger_i  (rpc_trigger_s),    // RPC value that triggers injection
        .current_rpc_i  (current_rpc_s),    // current RPC
        .level_i        (level_s),          // forced value (mode 01), corruption probability /256 (mode 11)
        .jitter_count_i (jitter_count_s),   // delay in cycles (mode 10), burst length-1 (mode 11)
        .modes_i    (error_modes_i),

        // IOs
        .gpio_o_in  (gpio_o_in),
        .gpio_o_out (gpio_o)
    );


    always_comb begin
        debug_s = '0;

        debug_s[255:248] = isr_push_s;
        debug_s[247:240] = rpc_trigger_s;
        debug_s[239]     = en_error_injection_s;
        debug_s[238]     = uart_error_debug_s;
    end


    debug_interface udebug_interface (
        .debug_i (debug_s),
        .addr_i  (addr_debug_s),
        .debug_o (debug_o)
    );


endmodule