// SPDX-License-Identifier: GPL-2.0
/*
 * MSI Stealth 16 AI+ (MS-2631): cap the dGPU D-Notifier level on USB-C power.
 *
 * The EC raises queries 0xD1-0xD5; the firmware's _QD1.._QD5 methods Notify
 * the dGPU with D-Notifier level 1 (full) .. 5 (lowest). Measured on USB-C:
 * D1 = 58.75 W limit, D2 = 40 W, D3 = 30 W and P8-locked, D4 = 20 W, D5 = 10 W.
 * On USB-C PD power (EC field PDWM) the EC sends D3 as soon as the GPU draws
 * ~27 W, so the GPU idles at 180 MHz under load.
 *
 * Handlers added with acpi_ec_add_query_handler() run instead of the firmware
 * _Qxx methods. While on USB-C PD and usbc_level is 1-5, a worse level from
 * the EC is replaced by _QD<usbc_level>; otherwise the EC's own _QDx runs.
 * Battery, barrel-charger power and usbc_level=0 keep the firmware behaviour.
 * The read-only usbc_pd parameter reports PDWM for userspace (1 = USB-C PD).
 */
#include <linux/acpi.h>
#include <linux/module.h>
#include <linux/mutex.h>

/* drivers/acpi/internal.h; exported but not in a public header. */
struct acpi_ec;
extern struct acpi_ec *first_ec;
typedef int (*acpi_ec_query_func)(void *data);
int acpi_ec_add_query_handler(struct acpi_ec *ec, u8 query_bit,
			      acpi_handle handle, acpi_ec_query_func func,
			      void *data);
void acpi_ec_remove_query_handler(struct acpi_ec *ec, u8 query_bit);

#define EC_PATH "\\_SB.PC00.LPCB.EC"
#define EC_SCIC 0xed /* _QDx methods write their query code here (field SCIC) */
#define LEVELS 5

static DEFINE_MUTEX(lock);
static acpi_handle qd[LEVELS + 1]; /* firmware _QD1.._QD5 */
static acpi_handle pdwm;           /* EC field: on USB-C PD power */
static int usbc_level;             /* 0 = firmware, 1-5 = worst level on USB-C */
static int ec_level;               /* last level the EC requested; 0 = none yet */
static bool ready;

static bool on_usbc_pd(void)
{
	unsigned long long val;

	return ACPI_SUCCESS(acpi_evaluate_integer(pdwm, NULL, NULL, &val)) && val;
}

static int capped(int level)
{
	if (usbc_level && level > usbc_level && on_usbc_pd())
		return usbc_level;
	return level;
}

/* Run the firmware's _QD<level>; leave SCIC holding the EC's own request. */
static void deliver(int level, int requested)
{
	acpi_evaluate_object(qd[level], NULL, NULL, NULL);
	if (level != requested)
		ec_write(EC_SCIC, 0xd0 + requested);
}

/* Re-deliver the EC's last request under the current cap. Call with lock held. */
static void reapply(void)
{
	if (!ready)
		return;
	if (ec_level)
		deliver(capped(ec_level), ec_level);
	else if (usbc_level && on_usbc_pd())
		acpi_evaluate_object(qd[usbc_level], NULL, NULL, NULL);
}

static int query_handler(void *data)
{
	int requested = (long)data;

	mutex_lock(&lock);
	ec_level = requested;
	deliver(capped(requested), requested);
	mutex_unlock(&lock);
	return 0;
}

static int usbc_level_set(const char *val, const struct kernel_param *kp)
{
	int level, ret;

	ret = kstrtoint(val, 0, &level);
	if (ret)
		return ret;
	if (level < 0 || level > LEVELS)
		return -EINVAL;

	mutex_lock(&lock);
	usbc_level = level;
	reapply();
	mutex_unlock(&lock);
	return 0;
}

static const struct kernel_param_ops usbc_level_ops = {
	.set = usbc_level_set,
	.get = param_get_int,
};
module_param_cb(usbc_level, &usbc_level_ops, &usbc_level, 0644);
MODULE_PARM_DESC(usbc_level,
		 "Worst dGPU D-Notifier level allowed on USB-C PD power (0 = firmware decides, 1 = full .. 5 = lowest); writing re-applies");

static int usbc_pd_get(char *buf, const struct kernel_param *kp)
{
	return sysfs_emit(buf, "%d\n", pdwm && on_usbc_pd());
}

static const struct kernel_param_ops usbc_pd_ops = {
	.get = usbc_pd_get,
};
module_param_cb(usbc_pd, &usbc_pd_ops, NULL, 0444);
MODULE_PARM_DESC(usbc_pd, "1 while running on USB-C PD power (EC field PDWM)");

static int __init dnotifier_init(void)
{
	char path[sizeof(EC_PATH "._QDx")];
	int i, ret;

	if (!first_ec)
		return -ENODEV;
	if (ACPI_FAILURE(acpi_get_handle(NULL, EC_PATH ".PDWM", &pdwm)))
		return -ENODEV;
	for (i = 1; i <= LEVELS; i++) {
		snprintf(path, sizeof(path), EC_PATH "._QD%d", i);
		if (ACPI_FAILURE(acpi_get_handle(NULL, path, &qd[i])))
			return -ENODEV;
	}

	for (i = 1; i <= LEVELS; i++) {
		ret = acpi_ec_add_query_handler(first_ec, 0xd0 + i, NULL,
						query_handler, (void *)(long)i);
		if (ret) {
			while (--i)
				acpi_ec_remove_query_handler(first_ec, 0xd0 + i);
			return ret;
		}
	}

	mutex_lock(&lock);
	ready = true;
	reapply();
	mutex_unlock(&lock);
	return 0;
}

static void __exit dnotifier_exit(void)
{
	int i;

	for (i = 1; i <= LEVELS; i++)
		acpi_ec_remove_query_handler(first_ec, 0xd0 + i);

	/* Hand the GPU back the level the EC last asked for. */
	mutex_lock(&lock);
	if (ec_level && capped(ec_level) != ec_level)
		acpi_evaluate_object(qd[ec_level], NULL, NULL, NULL);
	ready = false;
	mutex_unlock(&lock);
}

module_init(dnotifier_init);
module_exit(dnotifier_exit);

MODULE_DESCRIPTION("MSI MS-2631 dGPU D-Notifier cap on USB-C power");
MODULE_LICENSE("GPL");
