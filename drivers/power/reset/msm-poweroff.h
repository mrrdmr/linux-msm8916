/* SPDX-License-Identifier: GPL-2.0-only */
/* msm-poweroff.h - shared interface between msm-poweroff and qcom-pon */

#ifndef __MSM_POWEROFF_H
#define __MSM_POWEROFF_H

/* PM8916 PON PS_HOLD reset-type values (PON_PS_HOLD_RESET_CTL[3:0]) */
#define MSM_PON_RESET_WARM	0x01	/* MSM only; not all peripherals */
#define MSM_PON_RESET_SHUTDOWN	0x04
#define MSM_PON_RESET_HARD	0x07	/* MSM and all PMIC/SoC peripherals */

/**
 * msm_poweroff_register_pon_fn - Register the PM8916 PON reset-type callback.
 * @fn: Callback that programs PON_PS_HOLD_RESET_CTL for the requested type.
 *
 * Called by qcom-pon.c at probe time. msm-poweroff.c invokes it before dropping
 * PS_HOLD on every restart and poweroff, matching lk2nd's
 * pmic_reset_configure() sequence. Without it a normal kernel reboot reuses
 * whatever reset type the bootloader or a previous reset left in PON, which
 * can be SHUTDOWN and power the unit off instead of rebooting.
 */
void msm_poweroff_register_pon_fn(int (*fn)(u32 reset_type));

#endif /* __MSM_POWEROFF_H */
