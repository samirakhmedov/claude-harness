# Brief: Appointment booking service

## Goal

Provide a server-side service that lets clients book, move and cancel
appointments with a service provider.
The service answers requests from a web front end and from partner systems.

## Users

- Clients who book, move and cancel appointments.
- Staff who manage the schedule and see the bookings of their own team.
- Administrators who manage staff accounts and opening hours.

## Personal data

The service stores client names, contact details and appointment history.
Contact details are used for booking confirmations and reminders only.
Retention periods and deletion requests are not decided in this brief.

## External provider

Reminders are sent through an external messaging provider.
The provider is not chosen yet. The choice stays open and is decided later.

## Quality

- Booking requests get an answer within a short, agreed response time.
- A time slot is never booked twice.
- Every change to a booking is recorded with the time and the actor.
