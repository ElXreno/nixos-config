#include <Uefi.h>
#include <Library/BaseLib.h>
#include <Library/BaseMemoryLib.h>
#include <Library/DebugLib.h>
#include <Library/IoLib.h>
#include <Library/MemoryAllocationLib.h>
#include <Library/TimerLib.h>
#include <Library/UefiBootServicesTableLib.h>
#include <Protocol/DevicePath.h>
#include <Protocol/SimpleTextIn.h>
#include <Protocol/SimpleTextInEx.h>
#include <Guid/ConsoleInDevice.h>
#include <Guid/EventGroup.h>

#define VOL_UP_PAD_VAL_ADDR     0xFED0C058U
#define VOL_DN_PAD_VAL_ADDR     0xFED0C038U

#define EC_DATA_PORT            0x62
#define EC_SC_PORT              0x66
#define EC_SC_OBF               0x01
#define EC_SC_IBF               0x02
#define EC_SC_SCI_EVT           0x20
#define EC_CMD_QR_EC            0x84
#define EC_CMD_ACPI_ENABLE      0x90
#define EC_CMD_ACPI_DISABLE     0x91
#define EC_EVENT_POWER_BTN      0x1D

#define POLL_INTERVAL_100NS     200000ULL
#define DEBOUNCE_TICKS          2
#define REPEAT_DELAY_TICKS      25
#define REPEAT_RATE_TICKS       6

#define KEY_QUEUE_SIZE          32
#define MAX_KEY_NOTIFIES        16

#pragma pack(1)
typedef struct {
  VENDOR_DEVICE_PATH          Vendor;
  EFI_DEVICE_PATH_PROTOCOL    End;
} TABLET_BUTTONS_DEVICE_PATH;
#pragma pack()

typedef struct {
  BOOLEAN                     InUse;
  EFI_KEY_DATA                KeyData;
  EFI_KEY_NOTIFY_FUNCTION     NotifyFunction;
} KEY_NOTIFY_ENTRY;

STATIC TABLET_BUTTONS_DEVICE_PATH  mDevicePath = {
  {
    {
      HARDWARE_DEVICE_PATH,
      HW_VENDOR_DP,
      {
        (UINT8)(sizeof (VENDOR_DEVICE_PATH)),
        (UINT8)((sizeof (VENDOR_DEVICE_PATH)) >> 8)
      }
    },
    { 0x6C3A41E8, 0x9D2B, 0x4F52, { 0xB1, 0x04, 0x52, 0x10, 0x70, 0x00, 0x00, 0x01 } }
  },
  {
    END_DEVICE_PATH_TYPE,
    END_ENTIRE_DEVICE_PATH_SUBTYPE,
    {
      (UINT8)(sizeof (EFI_DEVICE_PATH_PROTOCOL)),
      (UINT8)((sizeof (EFI_DEVICE_PATH_PROTOCOL)) >> 8)
    }
  }
};

STATIC EFI_HANDLE        mHandle = NULL;
STATIC EFI_EVENT         mPollTimer = NULL;
STATIC EFI_EVENT         mExitBootServicesEvent = NULL;
STATIC BOOLEAN           mEcAcpiEnabled = FALSE;

STATIC EFI_KEY_DATA      mQueue[KEY_QUEUE_SIZE];
STATIC UINTN             mQueueHead = 0;
STATIC UINTN             mQueueTail = 0;
STATIC KEY_NOTIFY_ENTRY  mNotifies[MAX_KEY_NOTIFIES];

STATIC UINTN             mVolUpTicks = 0;
STATIC UINTN             mVolDnTicks = 0;
STATIC BOOLEAN           mComboFired = FALSE;

STATIC
BOOLEAN
EcWaitIbfClear (
  VOID
  )
{
  UINTN  Timeout;
  UINT8  St;

  for (Timeout = 0; Timeout < 5000; Timeout++) {
    St = IoRead8 (EC_SC_PORT);
    if (St == 0xFF) {
      return FALSE;
    }
    if ((St & EC_SC_IBF) == 0) {
      return TRUE;
    }
    MicroSecondDelay (1);
  }
  return FALSE;
}

STATIC
BOOLEAN
EcWaitObfSet (
  VOID
  )
{
  UINTN  Timeout;
  UINT8  St;

  for (Timeout = 0; Timeout < 5000; Timeout++) {
    St = IoRead8 (EC_SC_PORT);
    if (St == 0xFF) {
      return FALSE;
    }
    if ((St & EC_SC_OBF) != 0) {
      return TRUE;
    }
    MicroSecondDelay (1);
  }
  return FALSE;
}

STATIC
BOOLEAN
EcSendCmd (
  IN UINT8  Cmd
  )
{
  if (!EcWaitIbfClear ()) {
    return FALSE;
  }
  IoWrite8 (EC_SC_PORT, Cmd);
  return EcWaitIbfClear ();
}

STATIC
BOOLEAN
EcQueryEvent (
  OUT UINT8  *EventCode
  )
{
  UINT8  St;

  St = IoRead8 (EC_SC_PORT);
  if ((St == 0xFF) || ((St & EC_SC_SCI_EVT) == 0)) {
    return FALSE;
  }
  if (!EcWaitIbfClear ()) {
    return FALSE;
  }
  IoWrite8 (EC_SC_PORT, EC_CMD_QR_EC);
  if (!EcWaitObfSet ()) {
    return FALSE;
  }
  *EventCode = IoRead8 (EC_DATA_PORT);
  return TRUE;
}

STATIC
BOOLEAN
IsKeyMatch (
  IN EFI_KEY_DATA  *Registered,
  IN EFI_KEY_DATA  *Pressed
  )
{
  if ((Registered->Key.ScanCode == 0) &&
      (Registered->Key.UnicodeChar == 0) &&
      (Registered->KeyState.KeyShiftState == 0) &&
      (Registered->KeyState.KeyToggleState == 0))
  {
    return TRUE;
  }
  if ((Registered->Key.ScanCode != 0) &&
      (Registered->Key.ScanCode != Pressed->Key.ScanCode))
  {
    return FALSE;
  }
  if ((Registered->Key.UnicodeChar != 0) &&
      (Registered->Key.UnicodeChar != Pressed->Key.UnicodeChar))
  {
    return FALSE;
  }
  if ((Registered->KeyState.KeyShiftState & EFI_SHIFT_STATE_VALID) != 0) {
    if (Registered->KeyState.KeyShiftState != Pressed->KeyState.KeyShiftState) {
      return FALSE;
    }
  }
  return TRUE;
}

STATIC
VOID
EnqueueKey (
  IN UINT16  ScanCode,
  IN CHAR16  UnicodeChar
  )
{
  EFI_TPL       OldTpl;
  EFI_KEY_DATA  KeyData;
  UINTN         NextTail;
  UINTN         Idx;

  ZeroMem (&KeyData, sizeof (KeyData));
  KeyData.Key.ScanCode                = ScanCode;
  KeyData.Key.UnicodeChar             = UnicodeChar;
  KeyData.KeyState.KeyShiftState      = EFI_SHIFT_STATE_VALID;
  KeyData.KeyState.KeyToggleState     = EFI_TOGGLE_STATE_VALID;

  OldTpl   = gBS->RaiseTPL (TPL_NOTIFY);
  NextTail = (mQueueTail + 1) % KEY_QUEUE_SIZE;
  if (NextTail != mQueueHead) {
    mQueue[mQueueTail] = KeyData;
    mQueueTail         = NextTail;
  }
  gBS->RestoreTPL (OldTpl);

  for (Idx = 0; Idx < MAX_KEY_NOTIFIES; Idx++) {
    if (mNotifies[Idx].InUse &&
        (mNotifies[Idx].NotifyFunction != NULL) &&
        IsKeyMatch (&mNotifies[Idx].KeyData, &KeyData))
    {
      mNotifies[Idx].NotifyFunction (&KeyData);
    }
  }
}

STATIC
VOID
EFIAPI
TabletButtonsPollCallback (
  IN EFI_EVENT  Event,
  IN VOID       *Context
  )
{
  BOOLEAN  VolUp;
  BOOLEAN  VolDn;
  UINT8    EcEvt;
  UINTN    Limit;

  VolUp = ((MmioRead32 (VOL_UP_PAD_VAL_ADDR) & 1U) == 0);
  VolDn = ((MmioRead32 (VOL_DN_PAD_VAL_ADDR) & 1U) == 0);

  if (VolUp && VolDn) {
    if (!mComboFired) {
      mComboFired = TRUE;
      EnqueueKey (SCAN_ESC, CHAR_NULL);
    }
    mVolUpTicks = 0;
    mVolDnTicks = 0;
  } else if (!VolUp && !VolDn) {
    mComboFired = FALSE;
    mVolUpTicks = 0;
    mVolDnTicks = 0;
  } else if (!mComboFired) {
    if (VolUp) {
      mVolUpTicks++;
      mVolDnTicks = 0;
      if ((mVolUpTicks == DEBOUNCE_TICKS) ||
          ((mVolUpTicks >= REPEAT_DELAY_TICKS) &&
           (((mVolUpTicks - REPEAT_DELAY_TICKS) % REPEAT_RATE_TICKS) == 0)))
      {
        EnqueueKey (SCAN_UP, CHAR_NULL);
      }
    } else {
      mVolDnTicks++;
      mVolUpTicks = 0;
      if ((mVolDnTicks == DEBOUNCE_TICKS) ||
          ((mVolDnTicks >= REPEAT_DELAY_TICKS) &&
           (((mVolDnTicks - REPEAT_DELAY_TICKS) % REPEAT_RATE_TICKS) == 0)))
      {
        EnqueueKey (SCAN_DOWN, CHAR_NULL);
      }
    }
  }

  if (mEcAcpiEnabled) {
    for (Limit = 0; Limit < 4; Limit++) {
      if (!EcQueryEvent (&EcEvt)) {
        break;
      }
      if (EcEvt == EC_EVENT_POWER_BTN) {
        EnqueueKey (SCAN_NULL, CHAR_CARRIAGE_RETURN);
      }
    }
  }
}

STATIC
EFI_STATUS
EFIAPI
ButtonsReset (
  IN EFI_SIMPLE_TEXT_INPUT_PROTOCOL  *This,
  IN BOOLEAN                         ExtendedVerification
  )
{
  EFI_TPL  OldTpl;

  OldTpl     = gBS->RaiseTPL (TPL_NOTIFY);
  mQueueHead = 0;
  mQueueTail = 0;
  gBS->RestoreTPL (OldTpl);
  return EFI_SUCCESS;
}

STATIC
EFI_STATUS
DequeueKey (
  OUT EFI_KEY_DATA  *KeyData
  )
{
  EFI_TPL     OldTpl;
  EFI_STATUS  Status;

  OldTpl = gBS->RaiseTPL (TPL_NOTIFY);
  if (mQueueHead == mQueueTail) {
    Status = EFI_NOT_READY;
  } else {
    *KeyData   = mQueue[mQueueHead];
    mQueueHead = (mQueueHead + 1) % KEY_QUEUE_SIZE;
    Status     = EFI_SUCCESS;
  }
  gBS->RestoreTPL (OldTpl);
  return Status;
}

STATIC
EFI_STATUS
EFIAPI
ButtonsReadKeyStroke (
  IN  EFI_SIMPLE_TEXT_INPUT_PROTOCOL  *This,
  OUT EFI_INPUT_KEY                   *Key
  )
{
  EFI_KEY_DATA  KeyData;
  EFI_STATUS    Status;

  if (Key == NULL) {
    return EFI_INVALID_PARAMETER;
  }
  Status = DequeueKey (&KeyData);
  if (!EFI_ERROR (Status)) {
    *Key = KeyData.Key;
  }
  return Status;
}

STATIC
VOID
EFIAPI
ButtonsWaitForKey (
  IN EFI_EVENT  Event,
  IN VOID       *Context
  )
{
  if (mQueueHead != mQueueTail) {
    gBS->SignalEvent (Event);
  }
}

STATIC
EFI_STATUS
EFIAPI
ButtonsResetEx (
  IN EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL  *This,
  IN BOOLEAN                            ExtendedVerification
  )
{
  return ButtonsReset (NULL, ExtendedVerification);
}

STATIC
EFI_STATUS
EFIAPI
ButtonsReadKeyStrokeEx (
  IN  EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL  *This,
  OUT EFI_KEY_DATA                       *KeyData
  )
{
  if (KeyData == NULL) {
    return EFI_INVALID_PARAMETER;
  }
  return DequeueKey (KeyData);
}

STATIC
EFI_STATUS
EFIAPI
ButtonsSetState (
  IN EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL  *This,
  IN EFI_KEY_TOGGLE_STATE               *KeyToggleState
  )
{
  if (KeyToggleState == NULL) {
    return EFI_INVALID_PARAMETER;
  }
  return EFI_SUCCESS;
}

STATIC
EFI_STATUS
EFIAPI
ButtonsRegisterKeyNotify (
  IN  EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL  *This,
  IN  EFI_KEY_DATA                       *KeyData,
  IN  EFI_KEY_NOTIFY_FUNCTION            KeyNotificationFunction,
  OUT VOID                               **NotifyHandle
  )
{
  UINTN  Idx;

  if ((KeyData == NULL) || (KeyNotificationFunction == NULL) || (NotifyHandle == NULL)) {
    return EFI_INVALID_PARAMETER;
  }

  for (Idx = 0; Idx < MAX_KEY_NOTIFIES; Idx++) {
    if (!mNotifies[Idx].InUse) {
      mNotifies[Idx].InUse          = TRUE;
      mNotifies[Idx].KeyData        = *KeyData;
      mNotifies[Idx].NotifyFunction = KeyNotificationFunction;
      *NotifyHandle                 = &mNotifies[Idx];
      return EFI_SUCCESS;
    }
  }
  return EFI_OUT_OF_RESOURCES;
}

STATIC
EFI_STATUS
EFIAPI
ButtonsUnregisterKeyNotify (
  IN EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL  *This,
  IN VOID                               *NotificationHandle
  )
{
  UINTN  Idx;

  for (Idx = 0; Idx < MAX_KEY_NOTIFIES; Idx++) {
    if (mNotifies[Idx].InUse && (&mNotifies[Idx] == NotificationHandle)) {
      mNotifies[Idx].InUse          = FALSE;
      mNotifies[Idx].NotifyFunction = NULL;
      return EFI_SUCCESS;
    }
  }
  return EFI_INVALID_PARAMETER;
}

STATIC EFI_SIMPLE_TEXT_INPUT_PROTOCOL  mTextIn = {
  ButtonsReset,
  ButtonsReadKeyStroke,
  NULL
};

STATIC EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL  mTextInEx = {
  ButtonsResetEx,
  ButtonsReadKeyStrokeEx,
  NULL,
  ButtonsSetState,
  ButtonsRegisterKeyNotify,
  ButtonsUnregisterKeyNotify
};

STATIC
VOID
EFIAPI
OnExitBootServices (
  IN EFI_EVENT  Event,
  IN VOID       *Context
  )
{
  UINT8  EcEvt;
  UINTN  Limit;

  if (mPollTimer != NULL) {
    gBS->SetTimer (mPollTimer, TimerCancel, 0);
  }
  if (mEcAcpiEnabled) {
    for (Limit = 0; Limit < 8; Limit++) {
      if (!EcQueryEvent (&EcEvt)) {
        break;
      }
    }
    EcSendCmd (EC_CMD_ACPI_DISABLE);
    mEcAcpiEnabled = FALSE;
  }
}

EFI_STATUS
EFIAPI
TabletButtonsDxeEntry (
  IN EFI_HANDLE        ImageHandle,
  IN EFI_SYSTEM_TABLE  *SystemTable
  )
{
  EFI_STATUS  Status;

  Status = gBS->CreateEvent (
                  EVT_NOTIFY_WAIT,
                  TPL_NOTIFY,
                  ButtonsWaitForKey,
                  NULL,
                  &mTextIn.WaitForKey
                  );
  if (EFI_ERROR (Status)) {
    return Status;
  }

  Status = gBS->CreateEvent (
                  EVT_NOTIFY_WAIT,
                  TPL_NOTIFY,
                  ButtonsWaitForKey,
                  NULL,
                  &mTextInEx.WaitForKeyEx
                  );
  if (EFI_ERROR (Status)) {
    return Status;
  }

  Status = gBS->InstallMultipleProtocolInterfaces (
                  &mHandle,
                  &gEfiDevicePathProtocolGuid,
                  &mDevicePath,
                  &gEfiSimpleTextInProtocolGuid,
                  &mTextIn,
                  &gEfiSimpleTextInputExProtocolGuid,
                  &mTextInEx,
                  &gEfiConsoleInDeviceGuid,
                  NULL,
                  NULL
                  );
  if (EFI_ERROR (Status)) {
    return Status;
  }

  mEcAcpiEnabled = EcSendCmd (EC_CMD_ACPI_ENABLE);

  Status = gBS->CreateEvent (
                  EVT_TIMER | EVT_NOTIFY_SIGNAL,
                  TPL_CALLBACK,
                  TabletButtonsPollCallback,
                  NULL,
                  &mPollTimer
                  );
  if (!EFI_ERROR (Status)) {
    gBS->SetTimer (mPollTimer, TimerPeriodic, POLL_INTERVAL_100NS);
  }

  gBS->CreateEventEx (
         EVT_NOTIFY_SIGNAL,
         TPL_NOTIFY,
         OnExitBootServices,
         NULL,
         &gEfiEventExitBootServicesGuid,
         &mExitBootServicesEvent
         );

  return EFI_SUCCESS;
}
