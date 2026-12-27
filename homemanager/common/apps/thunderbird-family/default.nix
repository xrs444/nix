# Summary: Thunderbird wired to the shared Radicale family calendar and contacts (xdt1-t), set as the handler for calendar and contact files.
# The family password is not provisioned here; Thunderbird prompts on first sync and stores it.
{ ... }:
let
  radicale = "https://radicale.xrs444.net/family";
in
{
  programs.thunderbird = {
    enable = true;
    profiles.default.isDefault = true;
  };

  accounts.calendar = {
    basePath = ".calendar";
    accounts.family = {
      primary = true;
      remote = {
        type = "caldav";
        url = "${radicale}/calendar/";
        userName = "family";
      };
      thunderbird.enable = true;
    };
  };

  accounts.contact = {
    basePath = ".contacts";
    accounts.family = {
      remote = {
        type = "carddav";
        url = "${radicale}/contacts/";
        userName = "family";
      };
      thunderbird.enable = true;
    };
  };

  # Only the types Thunderbird's desktop file declares; text/vcard is the
  # canonical name of text/x-vcard.
  xdg.mimeApps.defaultApplications = {
    "text/calendar" = "thunderbird.desktop";
    "text/vcard" = "thunderbird.desktop";
    "text/x-vcard" = "thunderbird.desktop";
  };
}
