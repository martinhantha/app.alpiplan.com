import type { TenantAccess } from "~/server/utils/authz";
import { prisma } from "~/server/utils/prisma";

/**
 * Payment info is admin-only. It is deliberately not part of `appointmentSelect`, so no
 * appointment payload (lists, live events, widget, export) carries it unless an endpoint
 * explicitly attaches it here for an admin.
 */
export interface AppointmentPayment {
  paidAt: string | null;
  paidBy: { id: string; name: string } | null;
}

export function canSeeAppointmentPayment(access: TenantAccess): boolean {
  return access.role === "ADMIN" || access.role === "SUPERADMIN";
}

const paymentSelect = {
  id: true,
  paidAt: true,
  paidBy: { select: { id: true, name: true, email: true } },
} as const;

function toPayment(row: {
  paidAt: Date | null;
  paidBy: { id: string; name: string | null; email: string } | null;
}): AppointmentPayment {
  return {
    paidAt: row.paidAt?.toISOString() ?? null,
    paidBy: row.paidBy ? { id: row.paidBy.id, name: row.paidBy.name?.trim() || row.paidBy.email } : null,
  };
}

/** Adds `paidAt`/`paidBy` to each appointment; a no-op for non-admins. */
export async function withAppointmentPayment<A extends { id: string }>(
  access: TenantAccess,
  appointments: A[],
): Promise<Array<A & Partial<AppointmentPayment>>> {
  if (!canSeeAppointmentPayment(access) || !appointments.length) return appointments;
  const rows = await prisma.appointment.findMany({
    where: { tenantId: access.tenant.id, id: { in: appointments.map((item) => item.id) } },
    select: paymentSelect,
  });
  const byId = new Map(rows.map((row) => [row.id, toPayment(row)]));
  return appointments.map((item) => ({ ...item, ...(byId.get(item.id) ?? { paidAt: null, paidBy: null }) }));
}

export async function setAppointmentPaid(
  access: TenantAccess,
  appointmentId: string,
  paid: boolean,
): Promise<AppointmentPayment> {
  const row = await prisma.appointment.update({
    where: { id: appointmentId },
    data: paid
      ? { paidAt: new Date(), paidByUserId: access.actorUserId }
      : { paidAt: null, paidByUserId: null },
    select: paymentSelect,
  });
  return toPayment(row);
}
