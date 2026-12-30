import { prisma } from "../db.js";

/** Who can confirm that a parent is who they say (ADR-0031): the family's paired child devices, and its other owners and co-parents. */
export async function familyWitnesses(familyId: string, parentId: string): Promise<{ devices: number; parents: number; any: boolean }> {
  const [devices, parents] = await Promise.all([
    // Issue #790: a pending device is not a witness. It was created by an approved claim whose phone
    // has not yet made one accepted request, so it is neither the family's device (the list and the
    // count elsewhere exclude it) nor something that can receive and show the reset code.
    prisma.device.count({ where: { child: { familyId }, pairedAt: { not: null } } }),
    prisma.parent.count({ where: { familyId, id: { not: parentId }, role: { in: ["owner", "co-parent"] } } }),
  ]);
  return { devices, parents, any: devices > 0 || parents > 0 };
}
