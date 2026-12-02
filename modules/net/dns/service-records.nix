# The fleet's static service records, single-sourced — modules/net/dns/failover.nix
# renders them per backend; hosts/delphi/dns-front.nix answers them with frieren gone.
{
  "eisen.lan" = "100.119.172.99";
  "laya.lan" = "100.119.172.99";
  "tts.lan" = "100.119.172.99";
}
