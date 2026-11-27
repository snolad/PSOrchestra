// Groupes : une seule recherche (member=userDN) au lieu de GetGroups(), qui fait un bind par groupe
string userDn = this.DistinguishedName;
string domainDn = userDn.Substring(userDn.IndexOf("DC=", StringComparison.OrdinalIgnoreCase));
using (var root = new DirectoryEntry($"LDAP://{this.Context.ConnectedServer}/{domainDn}"))
using (var ds = new DirectorySearcher(root,
           $"(&(objectCategory=group)(member={EscapeLdapFilter(userDn)}))",
           new[] { "objectGUID", "name", "distinguishedName" }))
{
    ds.PageSize = 500;
    using (SearchResultCollection res = ds.FindAll())
    {
        foreach (SearchResult r in res)
        {
            result.Groups.Add(new AdGroupDto(
                new Guid((byte[])r.Properties["objectGUID"][0]),
                (string)r.Properties["name"][0],
                (string)r.Properties["distinguishedName"][0]));
        }
    }
}

private static string EscapeLdapFilter(string v) =>
    v.Replace("\\", "\\5c").Replace("*", "\\2a").Replace("(", "\\28")
     .Replace(")", "\\29").Replace("\0", "\\00");