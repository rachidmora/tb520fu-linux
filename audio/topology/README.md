# TB520FU audio topology (experimental)

Derived from linux-msm/audioreach-topology `sm8550/SM8550-HDK.m4` (BSD-3-Clause).
The Primary MI2S speaker path is replaced by a Secondary TDM0 path
(`MODULE_ID_TDM_SINK`, stream "Secondary TDM0 Playback", mixer `SEC_TDM_RX_0`),
which is what the TB520FU kernel patches and the UCM profile expect.

Build on the tablet:

    alsatplg -c Lenovo-YogaPadPro-TB520FU.conf -o Lenovo-YogaPadPro-TB520FU-tplg.bin
    sudo cp Lenovo-YogaPadPro-TB520FU-tplg.bin /usr/lib/firmware/qcom/sm8650/
