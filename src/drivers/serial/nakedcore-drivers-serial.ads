------------------------------------------------------------------------------
--  NakedCore Polled SMP-Safe UART Serial Console (COM1 0x3F8, 115200 8N1)  --
--  SPARK_Mode => On Contract Specification wrapping UART Hardware TCB.     --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package NakedCore.Drivers.Serial
  with Abstract_State => (Serial_State with External => (Async_Readers, Async_Writers)),
       Initializes    => Serial_State,
       SPARK_Mode     => On
is

   procedure Initialize
     with Global  => (In_Out => Serial_State),
          Depends => (Serial_State => Serial_State);

   procedure Put_Char (C : Character)
     with Global  => (In_Out => Serial_State),
          Depends => (Serial_State => (Serial_State, C));

   procedure Put_String (S : String)
     with Global  => (In_Out => Serial_State),
          Depends => (Serial_State => (Serial_State, S)),
          Pre     => S'Length <= 4096;

   procedure Put_Line (S : String)
     with Global  => (In_Out => Serial_State),
          Depends => (Serial_State => (Serial_State, S)),
          Pre     => S'Length <= 4096;

   procedure New_Line
     with Global  => (In_Out => Serial_State),
          Depends => (Serial_State => Serial_State);

   procedure Put_U64 (Val : Word_64)
     with Global  => (In_Out => Serial_State),
          Depends => (Serial_State => (Serial_State, Val));

   procedure Put_Hex_64 (Val : Word_64)
     with Global  => (In_Out => Serial_State),
          Depends => (Serial_State => (Serial_State, Val));

   procedure Try_Read_Byte (B : out Byte; Ready : out Boolean)
     with Global  => (In_Out => Serial_State),
          Depends => ((B, Ready, Serial_State) => Serial_State);

end NakedCore.Drivers.Serial;
