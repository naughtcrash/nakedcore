with Last_Chance_Handler;

package body System.Secondary_Stack is
   use type SSE.Storage_Offset;
   use type SSE.Integer_Address;

   Max_AP_Cores    : constant := 16;
   AP_Stack_Bytes  : constant SSE.Integer_Address := 32_768;
   AP_Arena_Bytes  : constant SSE.Integer_Address :=
     SSE.Integer_Address (Max_AP_Cores) * AP_Stack_Bytes;

   SS_Capacity : constant SSE.Storage_Count := 16_384;

   subtype Core_Slot is Natural range 0 .. Max_AP_Cores;

   type Per_Core_SS is record
      Top    : SSE.Storage_Count := 0;
      Buffer : SSE.Storage_Array (1 .. SS_Capacity) := (others => 0);
   end record with Alignment => 64;

   Stacks : array (Core_Slot) of Per_Core_SS;

   AP_Stacks_Base : SSE.Storage_Element
     with Import, Convention => C, External_Name => "ap_stacks_base";

   function Current_Slot return Core_Slot is
      Probe   : aliased Integer := 0;
      SP_Addr : constant SSE.Integer_Address := SSE.To_Integer (Probe'Address);
      AP_Base : constant SSE.Integer_Address :=
        SSE.To_Integer (AP_Stacks_Base'Address);
   begin
      if SP_Addr >= AP_Base and then SP_Addr < AP_Base + AP_Arena_Bytes then
         return Core_Slot (1 + Natural ((SP_Addr - AP_Base) / AP_Stack_Bytes));
      else
         return 0;
      end if;
   end Current_Slot;

   procedure SS_Allocate
     (Addr         : out Address;
      Storage_Size : SSE.Storage_Count;
      Alignment    : SSE.Storage_Count := Standard'Maximum_Alignment)
   is
      Slot      : constant Core_Slot := Current_Slot;
      Cur_Top   : constant SSE.Storage_Count := Stacks (Slot).Top;
      Align_Val : constant SSE.Storage_Count :=
        (if Alignment > 0 then Alignment else 16);
      Rem_Align : constant SSE.Storage_Count := Cur_Top mod Align_Val;
      Pad       : constant SSE.Storage_Count :=
        (if Rem_Align = 0 then 0 else Align_Val - Rem_Align);
      Start_Off : constant SSE.Storage_Count := Cur_Top + Pad;
   begin
      if Storage_Size < 0 or else Start_Off + Storage_Size > SS_Capacity then
         Last_Chance_Handler.Last_Chance_Handler (Null_Address, 52);
      end if;

      Stacks (Slot).Top := Start_Off + Storage_Size;
      if Storage_Size = 0 then
         Addr := Stacks (Slot).Buffer (1)'Address;
      else
         Addr := Stacks (Slot).Buffer (Start_Off + 1)'Address;
      end if;
   end SS_Allocate;

   function SS_Mark return Mark_Id is
      Slot : constant Core_Slot := Current_Slot;
   begin
      return Mark_Id (Stacks (Slot).Top);
   end SS_Mark;

   procedure SS_Release (M : Mark_Id) is
      Slot    : constant Core_Slot := Current_Slot;
      New_Top : constant SSE.Storage_Count := SSE.Storage_Count (M);
      Cur_Top : constant SSE.Storage_Count := Stacks (Slot).Top;
   begin
      if New_Top >= 0 and then New_Top < Cur_Top then
         for I in New_Top + 1 .. Cur_Top loop
            Stacks (Slot).Buffer (I) := 0;
         end loop;
         Stacks (Slot).Top := New_Top;
      end if;
   end SS_Release;

end System.Secondary_Stack;
