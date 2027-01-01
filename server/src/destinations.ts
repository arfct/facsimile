// Where a code may be texted, which depends on SMS_DELIVERY. A provider has its
// own list too (Twilio's geo permissions, the Telnyx profile's destinations);
// this one stops a request before it is counted or sent, and keeps out other
// +1 countries, which cost more, are used for SMS pumping and look like the US.

import type { SmsDelivery } from "./delivery";

type Country = "US" | "US territory" | "CA" | "AU" | "JP";

const codes = (list: string) => new Set(list.split(" "));

// +1 area codes, from NANPA's report of 2027-01-01
// (https://reports.nanpa.com/public/npa_report.csv), planned ones included.
const CANADA = codes(
  "204 226 236 249 250 257 263 273 289 306 343 354 365 367 368 382 387 403 416 418 428 431 437 438 450 460 468 474 " +
    "487 506 514 519 537 548 568 579 581 584 587 600 604 613 622 633 639 647 672 683 705 709 742 753 778 780 782 807 " +
    "819 825 851 867 871 873 879 902 905 926 942",
);
const TERRITORIES = codes("340 670 671 684 787 939");
const OTHER_COUNTRIES = codes("242 246 264 268 284 345 441 473 649 658 664 721 758 767 784 809 829 849 868 869 876");
// Toll-free and premium numbers, which take no codes.
const NOT_PHONES = codes("800 833 844 855 866 877 888 900");

function countryOf(number: string): Country | null {
  const area = /^\+1([2-9][0-9]{2})[2-9][0-9]{6}$/.exec(number)?.[1];
  if (area) {
    if (OTHER_COUNTRIES.has(area) || NOT_PHONES.has(area)) return null;
    if (CANADA.has(area)) return "CA";
    return TERRITORIES.has(area) ? "US territory" : "US";
  }
  // Mobile numbers only.
  if (/^\+614[0-9]{8}$/.test(number)) return "AU";
  if (/^\+81[6-9]0[0-9]{8}$/.test(number)) return "JP";
  return null;
}

const ALLOWED: Record<SmsDelivery, Set<Country>> = {
  "twilio-verify": new Set(["US", "US territory", "CA"]),
  // Where a toll-free sender reaches.
  "twilio-messaging": new Set(["US", "US territory", "CA"]),
  // What the Verify profile allows. It lists countries by ISO code, and the
  // territories have their own.
  "telnyx-verify": new Set(["US", "AU", "JP"]),
};

export function canText(number: string, delivery: SmsDelivery): boolean {
  const country = countryOf(number);
  return country !== null && ALLOWED[delivery].has(country);
}
