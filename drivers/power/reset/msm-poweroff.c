// SPDX-License-Identifier: GPL-2.0-only
/* Copyright (c) 2013, The Linux Foundation. All rights reserved.
 */

#include <linux/delay.h>
#include <linux/err.h>
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/io.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/platform_device.h>
#include <linux/module.h>
#include <linux/reboot.h>
#include <linux/pm.h>
#include <linux/string.h>
#include <linux/firmware/qcom/qcom_scm.h>

#include "msm-poweroff.h"

static void __iomem *msm_ps_hold;
static void __iomem *msm_imem_base;

#define MSM_IMEM_EDL_MAGIC1 0x322A4F99
#define MSM_IMEM_EDL_MAGIC2 0xC67E4350
#define MSM_IMEM_EDL_MAGIC3 0x77777777

#define IMEM_EDL_COOKIES_OFFSET    0xFE0

/*
 * Function pointer registered by qcom-pon.c at probe time.
 * Called before every PS_HOLD drop to program the PM8916 PON reset type,
 * matching lk2nd's pmic_reset_configure(PON_PSHOLD_WARM_RESET/SHUTDOWN).
 * Using a function pointer avoids a direct inter-.o extern reference
 * which is forbidden in the kernel's -shared -Bsymbolic vmlinux link.
 */
static int (*msm_pon_configure_reset_fn)(u32 reset_type);

/*
 * msm_poweroff_register_pon_fn - called by qcom-pon at probe to register
 * the PM8916 PS_HOLD reset-type callback.
 */
void msm_poweroff_register_pon_fn(int (*fn)(u32 reset_type))
{
	msm_pon_configure_reset_fn = fn;
}
EXPORT_SYMBOL_GPL(msm_poweroff_register_pon_fn);

static void msm_write_emergency_dload_magic(void)
{
	if (!msm_imem_base)
		return;

	/* Write 3 EDL magic cookies to 0x08600FE0 (matches lk2nd exactly) */
	writel(MSM_IMEM_EDL_MAGIC1, msm_imem_base + IMEM_EDL_COOKIES_OFFSET + 0x00);
	writel(MSM_IMEM_EDL_MAGIC2, msm_imem_base + IMEM_EDL_COOKIES_OFFSET + 0x04);
	writel(MSM_IMEM_EDL_MAGIC3, msm_imem_base + IMEM_EDL_COOKIES_OFFSET + 0x08);
	mb();
}

static int do_msm_restart(struct sys_off_data *data)
{
	if (data->cmd && (!strcmp(data->cmd, "edl") || !strcmp(data->cmd, "dload"))) {
		pr_emerg("MSM8916: EDL warm reset sequence (lk2nd-equivalent)\n");

		/*
		 * Reproduce the lk2nd EMERGENCY_DLOAD sequence:
		 *   1. Write IMEM EDL cookies (dsb equivalent: mb())
		 *   2. Set TCSR_BOOT_MISC_DETECT bit[0] = SCM_EDLOAD_MODE=0x01
		 *   3. Configure PM8916 PON PS_HOLD for warm reset
		 *   4. Halt PMIC arbiter (SCM SVC=0x9, CMD=0x1)
		 * No restart-reason write, no cache flush, no delay.
		 */
		msm_write_emergency_dload_magic();
		qcom_scm_set_edload_mode();
		if (msm_pon_configure_reset_fn)
			msm_pon_configure_reset_fn(MSM_PON_RESET_WARM);
		qcom_scm_halt_pmic_arbiter();
	} else if (msm_pon_configure_reset_fn) {
		/*
		 * Normal reboot: program PS_HOLD for a HARD reset before dropping
		 * it, matching lk2nd's reboot_device() (HARD_RESET for normal
		 * reboots; WARM is reserved for dload/fastboot/recovery).  A WARM
		 * reset resets the MSM but not all PMIC/SoC peripherals, so an
		 * active modem/WCNSS can survive it and corrupt the next boot.
		 * Without writing this PON_PS_HOLD_RESET_CTL keeps whatever the
		 * bootloader or previous reset left there; a stale SHUTDOWN (0x4)
		 * would power the unit off instead of resetting it.
		 */
		msm_pon_configure_reset_fn(MSM_PON_RESET_HARD);
	}

	writel(0, msm_ps_hold);
	mdelay(10000);

	return NOTIFY_DONE;
}

static int do_msm_poweroff(struct sys_off_data *data)
{
	/* Do not inherit a stale PON reset type: request shutdown explicitly. */
	if (msm_pon_configure_reset_fn)
		msm_pon_configure_reset_fn(MSM_PON_RESET_SHUTDOWN);

	writel(0, msm_ps_hold);
	mdelay(10000);

	return NOTIFY_DONE;
}

static int msm_restart_probe(struct platform_device *pdev)
{
	struct device_node *imem_np;
	struct resource imem_res;

	msm_ps_hold = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(msm_ps_hold))
		return PTR_ERR(msm_ps_hold);

	imem_np = of_find_compatible_node(NULL, NULL, "qcom,msm-imem");
	if (imem_np) {
		if (!of_address_to_resource(imem_np, 0, &imem_res))
			msm_imem_base = devm_ioremap(&pdev->dev, imem_res.start, resource_size(&imem_res));
		of_node_put(imem_np);
	}

	devm_register_sys_off_handler(&pdev->dev, SYS_OFF_MODE_RESTART,
				      130, do_msm_restart, NULL);

	devm_register_sys_off_handler(&pdev->dev, SYS_OFF_MODE_POWER_OFF,
				      SYS_OFF_PRIO_DEFAULT, do_msm_poweroff,
				      NULL);

	return 0;
}

static const struct of_device_id of_msm_restart_match[] = {
	{ .compatible = "qcom,pshold", },
	{},
};
MODULE_DEVICE_TABLE(of, of_msm_restart_match);

static struct platform_driver msm_restart_driver = {
	.probe = msm_restart_probe,
	.driver = {
		.name = "msm-restart",
		.of_match_table = of_match_ptr(of_msm_restart_match),
	},
};
builtin_platform_driver(msm_restart_driver);
