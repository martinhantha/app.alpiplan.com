import { getRouterParam, readBody } from "h3";
import { throwValidation } from "~/server/utils/api-errors";
import { setAppointmentPaid } from "~/server/utils/appointment-payment";
import { requireTenantAccess } from "~/server/utils/authz";
import { getAppointment } from "~/server/utils/scheduling";

/** Admin-only: mark an appointment as paid or unpaid. STAFF is rejected by the role check. */
export default defineEventHandler(async (event) => {
  const access = await requireTenantAccess(event, getRouterParam(event, "tenantId"), ["ADMIN"]);
  const body = ((await readBody(event)) ?? {}) as { paid?: unknown };
  if (typeof body.paid !== "boolean") {
    throwValidation("paid muss true oder false sein", { field: "paid" });
  }

  // Ensures the appointment exists, belongs to this tenant and is not deleted.
  const appointment = await getAppointment(access.tenant.id, getRouterParam(event, "appointmentId"));
  const payment = await setAppointmentPaid(access, appointment.id, body.paid);
  return { id: appointment.id, ...payment };
});
