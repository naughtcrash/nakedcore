pragma SPARK_Mode (Off);

with Interfaces;               use Interfaces;
with NakedCore.Arch.X86_64.IO; use NakedCore.Arch.X86_64.IO;

package body NakedCore.Drivers.Serial
  with SPARK_Mode => Off
is

   COM1_Base : constant Unsigned_16 := 16#03F8#;
   Reg_Data  : constant Unsigned_16 := COM1_Base + 0;
   Reg_IER   : constant Unsigned_16 := COM1_Base + 1;
   Reg_FCR   : constant Unsigned_16 := COM1_Base + 2;
   Reg_LCR   : constant Unsigned_16 := COM1_Base + 3;
   Reg_MCR   : constant Unsigned_16 := COM1_Base + 4;
   Reg_LSR   : constant Unsigned_16 := COM1_Base + 5;

   UART_Lock : aliased Unsigned_8 := 0;

   procedure Raw_Put_Char (C : Character) is
   begin
      for Spin in 1 .. 100_000 loop
         exit when (In_8 (Reg_LSR) and 16#20#) /= 0;
         CPU_Pause;
      end loop;
      Out_8 (Reg_Data, Unsigned_8 (Character'Pos (C)));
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
      Out_8 (Reg_IER,  16#00#); --  Disable UART interrupts
      Out_8 (Reg_LCR,  16#80#); --  Enable DLAB
      Out_8 (Reg_Data, 16#01#); --  Divisor 1 = 115200 baud
      Out_8 (Reg_IER,  16#00#);
      Out_8 (Reg_LCR,  16#03#); --  8 bits, no parity, 1 stop bit (8N1)
      Out_8 (Reg_FCR,  16#C7#); --  Enable & clear 14-byte FIFO
      Out_8 (Reg_MCR,  16#0B#); --  DTR | RTS | OUT2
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
      if (In_8 (Reg_LSR) and 16#01#) /= 0 then
         B     := In_8 (Reg_Data);
         Ready := True;
      else
         B     := 0;
         Ready := False;
      end if;
      Spin_Unlock (UART_Lock'Address);
   end Try_Read_Byte;

end NakedCore.Drivers.Serial;
