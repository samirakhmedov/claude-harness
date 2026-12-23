module.exports.bookSlot = (booked, slot) => (booked.includes(slot) ? null : [...booked, slot]);
