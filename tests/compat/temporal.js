const date = new Temporal.PlainDate(2024, 1, 15);
console.log(date.toString());
console.log(date.year, date.month, date.day, date.dayOfWeek, date.dayOfYear, date.weekOfYear);
console.log(date.daysInMonth, date.daysInYear, date.inLeapYear, date.monthCode);
console.log(date.add({ days: 1 }).toString());
console.log(date.add({ months: 1 }).toString());
console.log(new Temporal.PlainDate(2024, 1, 31).add({ months: 1 }).toString());
console.log(new Temporal.PlainDate(2024, 3, 31).subtract({ months: 1 }).toString());
console.log(date.until(new Temporal.PlainDate(2025, 2, 17), { largestUnit: "year" }).toString());
console.log(date.until(new Temporal.PlainDate(2024, 12, 14), { largestUnit: "month" }).toString());
console.log(date.until(new Temporal.PlainDate(2024, 1, 20)).toString());
console.log(Temporal.PlainDate.from("2024-01-15").toString());
console.log(Temporal.PlainDate.compare(new Temporal.PlainDate(2024, 1, 1), date));
console.log(date.equals(new Temporal.PlainDate(2024, 1, 15)));
console.log(date instanceof Temporal.PlainDate);
console.log(Temporal.PlainDate.from("2024-01-15") instanceof Temporal.PlainDate);

const time = new Temporal.PlainTime(14, 30);
console.log(time.toString());
console.log(time.hour, time.minute, time.second, time.millisecond);
console.log(time.add({ minutes: 45 }).toString());
console.log(time.add({ hours: 10 }).toString());
console.log(time.until(new Temporal.PlainTime(15, 15)).toString());

const dt = new Temporal.PlainDateTime(2024, 1, 15, 14, 30, 5, 6, 7, 8);
console.log(dt.toString());
console.log(dt.add({ hours: 10 }).toString());
console.log(dt.add({ months: 1 }).toString());
console.log(dt.toPlainDate().toString());
console.log(dt.toPlainTime().toString());

const duration = new Temporal.Duration(1, 2, 3, 4, 5, 6, 7, 8, 9);
console.log(duration.toString());
console.log(duration.years, duration.months, duration.weeks, duration.days);
console.log(duration.hours, duration.minutes, duration.seconds, duration.milliseconds, duration.microseconds, duration.nanoseconds);
console.log(duration.sign, duration.blank);
console.log(duration.negated().toString());
console.log(new Temporal.Duration(0, 0, 0, 2, 3, 4, 5).add({ days: 1 }).toString());
console.log(new Temporal.Duration(0, 0, 0, 2, 3, 4, 5).toString());
console.log(new Temporal.Duration(0, 0, 0, 2, 3, 4, 5).total({ unit: "days" }));

const ym = new Temporal.PlainYearMonth(2024, 2);
console.log(ym.toString());
console.log(ym.daysInMonth, ym.daysInYear, ym.inLeapYear, ym.monthCode);
console.log(ym.add({ months: 1 }).toString());
console.log(new Temporal.PlainYearMonth(2024, 1).until(new Temporal.PlainYearMonth(2025, 3)).toString());

const md = new Temporal.PlainMonthDay(2, 29);
console.log(md.toString());
console.log(md.monthCode);
console.log(Temporal.PlainMonthDay.from("--02-29").toString());
console.log(md.toPlainDate({ year: 2024 }).toString());

const instant = Temporal.Instant.from("2024-01-15T09:50:00Z");
console.log(instant.epochMilliseconds);
console.log(instant.toString());
console.log(Temporal.Instant.fromEpochMilliseconds(1705312200000).toString());
console.log(instant instanceof Temporal.Instant);
console.log(instant.add({ minutes: 10 }).toString());
const zoned = instant.toZonedDateTimeISO("UTC");
console.log(zoned.toString());
console.log(zoned.timeZoneId, zoned.offset);
console.log(zoned.toInstant().toString());
console.log(zoned.add({ hours: 1 }).toString());

const nowDate = Temporal.Now.plainDateISO();
const nowTime = Temporal.Now.plainTimeISO();
const nowInstant = Temporal.Now.instant();
const nowZoned = Temporal.Now.zonedDateTimeISO("UTC");
console.log(nowDate instanceof Temporal.PlainDate);
console.log(nowTime instanceof Temporal.PlainTime);
console.log(nowInstant instanceof Temporal.Instant);
console.log(nowZoned instanceof Temporal.ZonedDateTime);
console.log(Temporal.Now.timeZoneId().length > 0);
console.log(nowDate.toString().length > 0);

try {
  new Temporal.PlainDate(2024, 2, 30);
  console.log("no error");
} catch (error) {
  console.log(error instanceof RangeError);
}