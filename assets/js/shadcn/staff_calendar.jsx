import React, { useState } from "react";
import { format, isValid, parseISO } from "date-fns";
import { ru } from "react-day-picker/locale";
import { Calendar } from "./ui/calendar";
import { Button } from "./ui/button";

function parseDay(value) {
  const parsed = parseISO(value.slice(0, 10));
  return isValid(parsed) ? parsed : undefined;
}

function dateValue(day) {
  return format(day, "yyyy-MM-dd");
}

export function StaffCalendar({ fields, russian, applyLabel, commit }) {
  const start = parseDay(fields[0].value);
  const end = fields.length === 2 ? parseDay(fields[1].value) : undefined;
  const [range, setRange] = useState(start ? { from: start, to: end } : undefined);
  const firstAllowed = parseDay(fields[0].min);
  const lastAllowed = parseDay(fields.at(-1).max);
  const calendarProps = {
    locale: russian ? ru : undefined,
    defaultMonth: start || end,
    autoFocus: true,
    disabled: [
      ...(firstAllowed ? [{ before: firstAllowed }] : []),
      ...(lastAllowed ? [{ after: lastAllowed }] : []),
    ],
  };

  if (fields.length === 1) {
    return (
      <Calendar
        {...calendarProps}
        mode="single"
        selected={start}
        required
        onSelect={(day) => {
          if (day) commit([dateValue(day)]);
        }}
      />
    );
  }

  return (
    <>
      <Calendar
        {...calendarProps}
        mode="range"
        selected={range}
        onSelect={setRange}
        resetOnSelect
        excludeDisabled
      />
      <div className="flex justify-end border-t border-border p-3">
        <Button
          type="button"
          disabled={!range?.from}
          onClick={() => commit([dateValue(range.from), dateValue(range.to || range.from)])}
        >
          {applyLabel}
        </Button>
      </div>
    </>
  );
}
