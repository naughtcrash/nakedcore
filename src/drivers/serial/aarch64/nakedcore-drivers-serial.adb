------------------------------------------------------------------------------
--  NakedCore Polled SMP-Safe ARM PrimeCell PL011 MMIO UART Driver          --
--  Target: QEMU virt / ARM SBSA (0x0900_0000)                              --
------------------------------------------------------------------------------
pragma SPARK_Mode (Off);

with Interfaces;                use Interfaces;
with NakedCore.Arch.AArch64.IO; use NakedCore.Arch.AArch64.IO;

package body NakedCore.Drivers.Serial
  with SPARK_Mode => Off
is

   PL011_Base  : constant Unsigned_64 := 16#0900_0000#;
   Reg_UARTDR  : constant Unsigned_64 := PL011_Base + 16#000#;
   Reg_UARTFR  : constant Unsigned_64 := PL011_Base + 16#018#;
   Reg_IBRD    : constant Unsigned_64 := PL011_Base + 16#024#;
   Reg_FBRD    : constant Unsigned_64 := PL011_Base + 16#028#;
   Reg_LCR_H   : constant Unsigned_64 := PL011_Base + 16#02C#;
   Reg_UARTCR  : constant Unsigned_64 := PL011_Base + 16#030#;
   Reg_IMSC    : constant Unsigned_64 := PL011_Base + 16#038#;
   Reg_ICR     : constant Unsigned_64 := PL011_Base + 16#044#;

   FR_RXFE     : constant Unsigned_32 := 16#10#;
   FR_TXFF     : constant Unsigned_32 := 16#20#;

   UART_Lock   : aliased Unsigned_8 := 0;

   procedure Raw_Put_Char (C : Character) is
   begin
      for Spin in 1 .. 100_000 loop
         exit when (MMIO_Read_32 (Reg_UARTFR) and FR_TXFF) = 0;
         CPU_Yield;
      end loop;
      MMIO_Write_32 (Reg_UARTDR, Unsigned_32 (Character'Pos (C)));
   end Raw_Put_Char;

   procedure Raw_Put_String (S : String) is
   begin
      for I in S'Range loop
         Raw_Put_Char (S (I));
      end loop;
   end Raw_Put_String;

   procedure Initialize is
   begin
      Spin_Lock (UART_Lock'Address);
      MMIO_Write_32 (Reg_UARTCR, 0);        --  Disable PL011 during setup
      MMIO_Write_32 (Reg_IMSC,   0);        --  Mask all UART interrupts (polled)
      MMIO_Write_32 (Reg_ICR,    16#07FF#); --  Clear pending interrupts
      MMIO_Write_32 (Reg_IBRD,   13);       --  115200 baud @ 24 MHz UARTCLK
      MMIO_Write_32 (Reg_FBRD,   1);
      MMIO_Write_32 (Reg_LCR_H,  16#0070#); --  8N1 + Enable FIFOs
      MMIO_Write_32 (Reg_UARTCR, 16#0301#); --  UARTEN | TXE | RXE
      Spin_Unlock (UART_Lock'Address);
   end Initialize;

   procedure Put_Char (C : Character) is
   begin
      Spin_Lock (UART_Lock'Address);
      Raw_Put_Char (C);
      Spin_Unlock (UART_Lock'Address);
   end Put_Char;

   procedure Put_String (S : String) is
   begin
      Spin_Lock (UART_Lock'Address);
      Raw_Put_String (S);
      Spin_Unlock (UART_Lock'Address);
   end Put_String;

   procedure Put_Line (S : String) is
   begin
      Spin_Lock (UART_Lock'Address);
      Raw_Put_String (S);
      Raw_Put_Char (ASCII.CR);
      Raw_Put_Char (ASCII.LF);
      Spin_Unlock (UART_Lock'Address);
   end Put_Line;

   procedure New_Line is
   begin
      Spin_Lock (UART_Lock'Address);
      Raw_Put_Char (ASCII.CR);
      Raw_Put_Char (ASCII.LF);
      Spin_Unlock (UART_Lock'Address);
   end New_Line;

   procedure Put_U64 (Val : Word_64) is
      V   : Unsigned_64 := Val;
      Buf : String (1 .. 20) := (others => '0');
      Idx : Positive := 20;
   begin
      Spin_Lock (UART_Lock'Address);
      if V = 0 then
         Raw_Put_Char ('0');
      else
         while V > 0 loop
            Buf (Idx) := Character'Val (Character'Pos ('0') + Natural (V mod 10));
            V := V / 10;
            exit when V = 0 or else Idx = 1;
            Idx := Idx - 1;
         end loop;
         Raw_Put_String (Buf (Idx .. 20));
      end if;
      Spin_Unlock (UART_Lock'Address);
   end Put_U64;

   procedure Put_Hex_64 (Val : Word_64) is
      Hex : constant String (1 .. 16) := "0123456789ABCDEF";
      Buf : String (1 .. 18) := "0x0000000000000000";
   begin
      for I in 0 .. 15 loop
         declare
            Nib : constant Natural :=
              Natural (Shift_Right (Val, (15 - I) * 4) and 16#0F#);
         begin
            Buf (3 + I) := Hex (Nib + 1);
         end;
      end loop;
      Put_String (Buf);
   end Put_Hex_64;

   procedure Try_Read_Byte (B : out Byte; Ready : out Boolean) is
   begin
      Spin_Lock (UART_Lock'Address);
      if (MMIO_Read_32 (Reg_UARTFR) and FR_RXFE) = 0 then
         B     := Byte (MMIO_Read_32 (Reg_UARTDR) and 16#FF#);
         Ready := True;
      else
         B     := 0;
         Ready := False;
      end if;
      Spin_Unlock (UART_Lock'Address);
   end Try_Read_Byte;

end NakedCore.Drivers.Serial;
