defmodule Smalt.Network.A do
  @moduledoc """
  Microsoft.Network/dnszones/A (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.AAAA do
  @moduledoc """
  Microsoft.Network/dnszones/AAAA (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.AccessRule do
  @moduledoc """
  Microsoft.Network/networkSecurityPerimeters/profiles/accessRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.Profile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.AddressPrefixSet do
  @moduledoc """
  Microsoft.Network/applicationSecurityGroups/addressPrefixSets (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ApplicationSecurityGroup do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ApplicationGateway do
  @moduledoc """
  Microsoft.Network/applicationGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ApplicationGatewayAvailableSslOption do
  @moduledoc """
  Microsoft.Network/applicationGatewayAvailableSslOptions (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ApplicationGatewayWafDynamicManifest do
  @moduledoc """
  Microsoft.Network/locations/applicationGatewayWafDynamicManifests (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ApplicationGatewayWebApplicationFirewallPolicy do
  @moduledoc """
  Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ApplicationSecurityGroup do
  @moduledoc """
  Microsoft.Network/applicationSecurityGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.AuthenticationPolicy do
  @moduledoc """
  Microsoft.Network/authenticationPolicies (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.Authorization do
  @moduledoc """
  Microsoft.Network/expressRouteCircuits/authorizations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ExpressRouteCircuit do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.AzureEndpoint do
  @moduledoc """
  Microsoft.Network/trafficmanagerprofiles/AzureEndpoints (api-version 2026-09-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.Trafficmanagerprofile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.AzureFirewall do
  @moduledoc """
  Microsoft.Network/azureFirewalls (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.AzureWebCategory do
  @moduledoc """
  Microsoft.Network/azureWebCategories (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.BackendAddressPool do
  @moduledoc """
  Microsoft.Network/loadBalancers/backendAddressPools (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.LoadBalancer do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.BastionHost do
  @moduledoc """
  Microsoft.Network/bastionHosts (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.BgpConnection do
  @moduledoc """
  Microsoft.Network/virtualHubs/bgpConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualHub do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.CAA do
  @moduledoc """
  Microsoft.Network/dnsZones/CAA (api-version 2018-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Capability do
  @moduledoc """
  Microsoft.Network/virtualNetworkAppliances/capabilities (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualNetworkAppliance do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.CloudServiceSlot do
  @moduledoc """
  Microsoft.Network/cloudServiceSlots (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.CNAME do
  @moduledoc """
  Microsoft.Network/dnszones/CNAME (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Commit do
  @moduledoc """
  Microsoft.Network/networkManagers/commits (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ConfigurationPolicyGroup do
  @moduledoc """
  Microsoft.Network/vpnServerConfigurations/configurationPolicyGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VpnServerConfiguration do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Connection do
  @moduledoc """
  Microsoft.Network/connections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ConnectionAnalyzer do
  @moduledoc """
  Microsoft.Network/networkWatchers/connectionAnalyzers (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkWatcher do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ConnectionMonitor do
  @moduledoc """
  Microsoft.Network/networkWatchers/connectionMonitors (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkWatcher do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ConnectionPolicy do
  @moduledoc """
  Microsoft.Network/virtualHubs/connectionPolicies (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualHub do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ConnectivityConfiguration do
  @moduledoc """
  Microsoft.Network/networkManagers/connectivityConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.CustomIpPrefix do
  @moduledoc """
  Microsoft.Network/customIpPrefixes (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DdosCustomPolicy do
  @moduledoc """
  Microsoft.Network/ddosCustomPolicies (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DdosProtectionPlan do
  @moduledoc """
  Microsoft.Network/ddosProtectionPlans (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DefaultSecurityRule do
  @moduledoc """
  Microsoft.Network/networkSecurityGroups/defaultSecurityRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkSecurityGroup do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.DnsForwardingRuleset do
  @moduledoc """
  Microsoft.Network/dnsForwardingRulesets (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DnsResolver do
  @moduledoc """
  Microsoft.Network/dnsResolvers (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DnsResolverDomainList do
  @moduledoc """
  Microsoft.Network/dnsResolverDomainLists (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DnsResolverPolicy do
  @moduledoc """
  Microsoft.Network/dnsResolverPolicies (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DnsSecurityRule do
  @moduledoc """
  Microsoft.Network/dnsResolverPolicies/dnsSecurityRules (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsResolverPolicy do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.DnsZone do
  @moduledoc """
  Microsoft.Network/dnsZones (api-version 2018-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.DnssecConfig do
  @moduledoc """
  Microsoft.Network/dnsZones/dnssecConfigs (api-version 2023-07-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.DS do
  @moduledoc """
  Microsoft.Network/dnsZones/DS (api-version 2023-07-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.DscpConfiguration do
  @moduledoc """
  Microsoft.Network/dscpConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.Endpoint do
  @moduledoc """
  Microsoft.Network/privateTrafficManagerProfiles/endpoints (api-version 2026-10-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.PrivateTrafficManagerProfile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Experiment do
  @moduledoc """
  Microsoft.Network/NetworkExperimentProfiles/Experiments (api-version 2026-04-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkExperimentProfile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ExpressRouteCircuit do
  @moduledoc """
  Microsoft.Network/expressRouteCircuits (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ExpressRouteConnection do
  @moduledoc """
  Microsoft.Network/expressRouteGateways/expressRouteConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ExpressRouteGateway do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ExpressRouteCrossConnection do
  @moduledoc """
  Microsoft.Network/expressRouteCrossConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ExpressRouteGateway do
  @moduledoc """
  Microsoft.Network/expressRouteGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ExpressRouteLag do
  @moduledoc """
  Microsoft.Network/expressRouteLags (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ExpressRoutePort do
  @moduledoc """
  Microsoft.Network/ExpressRoutePorts (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ExpressRoutePortsLocation do
  @moduledoc """
  Microsoft.Network/ExpressRoutePortsLocations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ExpressRouteProviderPort do
  @moduledoc """
  Microsoft.Network/expressRouteProviderPorts (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ExternalEndpoint do
  @moduledoc """
  Microsoft.Network/trafficmanagerprofiles/ExternalEndpoints (api-version 2026-09-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.Trafficmanagerprofile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.FirewallPolicy do
  @moduledoc """
  Microsoft.Network/firewallPolicies (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.FirewallPolicyDraft do
  @moduledoc """
  Microsoft.Network/firewallPolicies/firewallPolicyDrafts (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.FirewallPolicy do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.FirstPartyServiceTag do
  @moduledoc """
  Microsoft.Network/firstPartyServiceTags (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.FlowLog do
  @moduledoc """
  Microsoft.Network/networkWatchers/flowLogs (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkWatcher do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ForwardingRule do
  @moduledoc """
  Microsoft.Network/dnsForwardingRulesets/forwardingRules (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsForwardingRuleset do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.FrontDoor do
  @moduledoc """
  Microsoft.Network/frontDoors (api-version 2026-04-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.FrontDoorWebApplicationFirewallPolicy do
  @moduledoc """
  Microsoft.Network/FrontDoorWebApplicationFirewallPolicies (api-version 2026-04-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.FrontendEndpoint do
  @moduledoc """
  Microsoft.Network/frontDoors/frontendEndpoints (api-version 2026-04-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.FrontDoor do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.FrontendIPConfiguration do
  @moduledoc """
  Microsoft.Network/loadBalancers/frontendIPConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.LoadBalancer do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.HealthPolicy do
  @moduledoc """
  Microsoft.Network/privateTrafficManagerProfiles/healthPolicies (api-version 2026-10-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.PrivateTrafficManagerProfile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.HeatMap do
  @moduledoc """
  Microsoft.Network/trafficmanagerprofiles/heatMaps (api-version 2026-09-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.Trafficmanagerprofile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.HubRouteTable do
  @moduledoc """
  Microsoft.Network/virtualHubs/hubRouteTables (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualHub do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.HubVirtualNetworkConnection do
  @moduledoc """
  Microsoft.Network/virtualHubs/hubVirtualNetworkConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualHub do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.InboundEndpoint do
  @moduledoc """
  Microsoft.Network/dnsResolvers/inboundEndpoints (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsResolver do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.InboundNatRule do
  @moduledoc """
  Microsoft.Network/loadBalancers/inboundNatRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.LoadBalancer do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.InboundSecurityRule do
  @moduledoc """
  Microsoft.Network/networkVirtualAppliances/inboundSecurityRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkVirtualAppliance do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.InterconnectGroup do
  @moduledoc """
  Microsoft.Network/interconnectGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.InterfaceEndpoint do
  @moduledoc """
  Microsoft.Network/interfaceEndpoints (api-version 2019-02-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.IpAllocation do
  @moduledoc """
  Microsoft.Network/IpAllocations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.IpConfiguration do
  @moduledoc """
  Microsoft.Network/networkInterfaces/ipConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkInterface do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.IpGroup do
  @moduledoc """
  Microsoft.Network/ipGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.IpamPool do
  @moduledoc """
  Microsoft.Network/networkManagers/ipamPools (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.KubeSelectorGroup do
  @moduledoc """
  Microsoft.Network/firewallPolicies/kubeSelectorGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.FirewallPolicy do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Link do
  @moduledoc """
  Microsoft.Network/ExpressRoutePorts/links (api-version 2025-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ExpressRoutePort do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.LinkReference do
  @moduledoc """
  Microsoft.Network/networkSecurityPerimeters/linkReferences (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkSecurityPerimeter do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.LoadBalancer do
  @moduledoc """
  Microsoft.Network/loadBalancers (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.LoadBalancingRule do
  @moduledoc """
  Microsoft.Network/loadBalancers/loadBalancingRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.LoadBalancer do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.LocalNetworkGateway do
  @moduledoc """
  Microsoft.Network/localNetworkGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.LoggingConfiguration do
  @moduledoc """
  Microsoft.Network/networkSecurityPerimeters/loggingConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkSecurityPerimeter do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.MX do
  @moduledoc """
  Microsoft.Network/dnszones/MX (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.NAPTR do
  @moduledoc """
  Microsoft.Network/dnsZones/NAPTR (api-version 2023-07-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.NatGateway do
  @moduledoc """
  Microsoft.Network/natGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NatRule do
  @moduledoc """
  Microsoft.Network/virtualNetworkGateways/natRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualNetworkGateway do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.NestedEndpoint do
  @moduledoc """
  Microsoft.Network/trafficmanagerprofiles/NestedEndpoints (api-version 2026-09-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.Trafficmanagerprofile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.NetworkExperimentProfile do
  @moduledoc """
  Microsoft.Network/NetworkExperimentProfiles (api-version 2026-04-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkGroup do
  @moduledoc """
  Microsoft.Network/networkManagers/networkGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.NetworkInterface do
  @moduledoc """
  Microsoft.Network/networkInterfaces (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkManager do
  @moduledoc """
  Microsoft.Network/networkManagers (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkManagerConnection do
  @moduledoc """
  Microsoft.Network/managementGroups/networkManagerConnections (api-version 2021-05-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkProfile do
  @moduledoc """
  Microsoft.Network/networkProfiles (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkSecurityGroup do
  @moduledoc """
  Microsoft.Network/networkSecurityGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkSecurityPerimeter do
  @moduledoc """
  Microsoft.Network/networkSecurityPerimeters (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkVirtualAppliance do
  @moduledoc """
  Microsoft.Network/networkVirtualAppliances (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkVirtualApplianceConnection do
  @moduledoc """
  Microsoft.Network/networkVirtualAppliances/networkVirtualApplianceConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkVirtualAppliance do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.NetworkVirtualApplianceSku do
  @moduledoc """
  Microsoft.Network/networkVirtualApplianceSkus (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NetworkWatcher do
  @moduledoc """
  Microsoft.Network/networkWatchers (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.NS do
  @moduledoc """
  Microsoft.Network/dnszones/NS (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.OutboundEndpoint do
  @moduledoc """
  Microsoft.Network/dnsResolvers/outboundEndpoints (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsResolver do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.OutboundRule do
  @moduledoc """
  Microsoft.Network/loadBalancers/outboundRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.LoadBalancer do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.P2sVpnServerConfiguration do
  @moduledoc """
  Microsoft.Network/virtualWans/p2sVpnServerConfigurations (api-version 2019-07-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualWan do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.P2svpnGateway do
  @moduledoc """
  Microsoft.Network/p2svpnGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.PacketCapture do
  @moduledoc """
  Microsoft.Network/networkWatchers/packetCaptures (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkWatcher do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.PeerConnection do
  @moduledoc """
  Microsoft.Network/expressRouteCircuits/peerings/peerConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.Peering do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Peering do
  @moduledoc """
  Microsoft.Network/expressRouteCircuits/peerings (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ExpressRouteCircuit do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.PredefinedPolicy do
  @moduledoc """
  Microsoft.Network/applicationGatewayAvailableSslOptions/predefinedPolicies (api-version 2025-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ApplicationGatewayAvailableSslOption do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.PrivateDnsZone do
  @moduledoc """
  Microsoft.Network/privateDnsZones (api-version 2024-06-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.PrivateDnsZoneGroup do
  @moduledoc """
  Microsoft.Network/privateEndpoints/privateDnsZoneGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.PrivateEndpoint do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.PrivateEndpoint do
  @moduledoc """
  Microsoft.Network/privateEndpoints (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.PrivateEndpointConnection do
  @moduledoc """
  Microsoft.Network/applicationGateways/privateEndpointConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ApplicationGateway do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.PrivateLinkService do
  @moduledoc """
  Microsoft.Network/privateLinkServices (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.PrivateTrafficManagerProfile do
  @moduledoc """
  Microsoft.Network/privateTrafficManagerProfiles (api-version 2026-10-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.Probe do
  @moduledoc """
  Microsoft.Network/loadBalancers/probes (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.LoadBalancer do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ProbingGateway do
  @moduledoc """
  Microsoft.Network/privateTrafficManagerProfiles/probingGateways (api-version 2026-02-09-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.PrivateTrafficManagerProfile do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Profile do
  @moduledoc """
  Microsoft.Network/networkSecurityPerimeters/profiles (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkSecurityPerimeter do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.PTR do
  @moduledoc """
  Microsoft.Network/dnszones/PTR (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.PublicIPAddresse do
  @moduledoc """
  Microsoft.Network/publicIPAddresses (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.PublicIPPrefix do
  @moduledoc """
  Microsoft.Network/publicIPPrefixes (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ReachabilityAnalysisIntent do
  @moduledoc """
  Microsoft.Network/networkManagers/verifierWorkspaces/reachabilityAnalysisIntents (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VerifierWorkspace do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ReachabilityAnalysisRun do
  @moduledoc """
  Microsoft.Network/networkManagers/verifierWorkspaces/reachabilityAnalysisRuns (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VerifierWorkspace do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ResourceAssociation do
  @moduledoc """
  Microsoft.Network/networkSecurityPerimeters/resourceAssociations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkSecurityPerimeter do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Route do
  @moduledoc """
  Microsoft.Network/routeTables/routes (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.RouteTable do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RouteFilter do
  @moduledoc """
  Microsoft.Network/routeFilters (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.RouteFilterRule do
  @moduledoc """
  Microsoft.Network/routeFilters/routeFilterRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.RouteFilter do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RouteMap do
  @moduledoc """
  Microsoft.Network/virtualHubs/routeMaps (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualHub do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RouteTable do
  @moduledoc """
  Microsoft.Network/routeTables (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.RoutingConfiguration do
  @moduledoc """
  Microsoft.Network/networkManagers/routingConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RoutingIntent do
  @moduledoc """
  Microsoft.Network/virtualHubs/routingIntent (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualHub do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Rule do
  @moduledoc """
  Microsoft.Network/networkManagers/routingConfigurations/ruleCollections/rules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.RuleCollection do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RuleCollection do
  @moduledoc """
  Microsoft.Network/networkManagers/routingConfigurations/ruleCollections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.RoutingConfiguration do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RuleCollectionGroup do
  @moduledoc """
  Microsoft.Network/firewallPolicies/ruleCollectionGroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.FirewallPolicy do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RuleCollectionGroupDraft do
  @moduledoc """
  Microsoft.Network/firewallPolicies/ruleCollectionGroups/ruleCollectionGroupDrafts (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.RuleCollectionGroup do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RuleGroup do
  @moduledoc """
  Microsoft.Network/firewallPolicies/ruleGroups (api-version 2020-04-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.FirewallPolicy do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.RulesEngine do
  @moduledoc """
  Microsoft.Network/frontDoors/rulesEngines (api-version 2026-04-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.FrontDoor do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ScopeConnection do
  @moduledoc """
  Microsoft.Network/networkManagers/scopeConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.SecurityAdminConfiguration do
  @moduledoc """
  Microsoft.Network/networkManagers/securityAdminConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.SecurityPartnerProvider do
  @moduledoc """
  Microsoft.Network/securityPartnerProviders (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.SecurityRule do
  @moduledoc """
  Microsoft.Network/networkSecurityGroups/securityRules (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkSecurityGroup do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.SecurityUserConfiguration do
  @moduledoc """
  Microsoft.Network/networkManagers/securityUserConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ServiceEndpointPolicy do
  @moduledoc """
  Microsoft.Network/serviceEndpointPolicies (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.ServiceEndpointPolicyDefinition do
  @moduledoc """
  Microsoft.Network/serviceEndpointPolicies/serviceEndpointPolicyDefinitions (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.ServiceEndpointPolicy do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.ServiceGateway do
  @moduledoc """
  Microsoft.Network/serviceGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.SharedKey do
  @moduledoc """
  Microsoft.Network/vpnGateways/vpnConnections/vpnLinkConnections/sharedKeys (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VpnLinkConnection do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.SignatureOverride do
  @moduledoc """
  Microsoft.Network/firewallPolicies/signatureOverrides (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.FirewallPolicy do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Site do
  @moduledoc """
  Microsoft.Network/topologyMaps/sites (api-version 2026-10-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.TopologyMap do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.SOA do
  @moduledoc """
  Microsoft.Network/dnszones/SOA (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.SRV do
  @moduledoc """
  Microsoft.Network/dnszones/SRV (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.StaticCidr do
  @moduledoc """
  Microsoft.Network/networkManagers/ipamPools/staticCidrs (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.IpamPool do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.StaticMember do
  @moduledoc """
  Microsoft.Network/networkManagers/networkGroups/staticMembers (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkGroup do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Subgroup do
  @moduledoc """
  Microsoft.Network/interconnectGroups/subgroups (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.InterconnectGroup do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.Subnet do
  @moduledoc """
  Microsoft.Network/virtualnetworks/subnets (api-version 2015-06-15)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.Virtualnetwork do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.TapConfiguration do
  @moduledoc """
  Microsoft.Network/networkInterfaces/tapConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkInterface do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.TLSA do
  @moduledoc """
  Microsoft.Network/dnsZones/TLSA (api-version 2023-07-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.TopologyMap do
  @moduledoc """
  Microsoft.Network/topologyMaps (api-version 2026-10-01-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.TrafficManagerGeographicHierarchy do
  @moduledoc """
  Microsoft.Network/trafficManagerGeographicHierarchies (api-version 2026-09-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.TrafficManagerUserMetricsKey do
  @moduledoc """
  Microsoft.Network/trafficManagerUserMetricsKeys (api-version 2026-09-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.Trafficmanagerprofile do
  @moduledoc """
  Microsoft.Network/trafficmanagerprofiles (api-version 2026-09-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.TXT do
  @moduledoc """
  Microsoft.Network/dnszones/TXT (api-version 2015-05-04-preview)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsZone do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.VerifierWorkspace do
  @moduledoc """
  Microsoft.Network/networkManagers/verifierWorkspaces (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkManager do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.VirtualApplianceSite do
  @moduledoc """
  Microsoft.Network/networkVirtualAppliances/virtualApplianceSites (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.NetworkVirtualAppliance do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.VirtualHub do
  @moduledoc """
  Microsoft.Network/virtualHubs (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VirtualNetwork do
  @moduledoc """
  Microsoft.Network/virtualNetworks (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VirtualNetworkAppliance do
  @moduledoc """
  Microsoft.Network/virtualNetworkAppliances (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VirtualNetworkGateway do
  @moduledoc """
  Microsoft.Network/virtualNetworkGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VirtualNetworkLink do
  @moduledoc """
  Microsoft.Network/dnsForwardingRulesets/virtualNetworkLinks (api-version 2025-05-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.DnsForwardingRuleset do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.VirtualNetworkPeering do
  @moduledoc """
  Microsoft.Network/virtualNetworks/virtualNetworkPeerings (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VirtualNetwork do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.VirtualNetworkTap do
  @moduledoc """
  Microsoft.Network/virtualNetworkTaps (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VirtualRouter do
  @moduledoc """
  Microsoft.Network/virtualRouters (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VirtualWan do
  @moduledoc """
  Microsoft.Network/virtualWans (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VpnConnection do
  @moduledoc """
  Microsoft.Network/vpnGateways/vpnConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VpnGateway do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.VpnGateway do
  @moduledoc """
  Microsoft.Network/vpnGateways (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VpnLinkConnection do
  @moduledoc """
  Microsoft.Network/vpnGateways/vpnConnections/vpnLinkConnections (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VpnConnection do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end

defmodule Smalt.Network.VpnServerConfiguration do
  @moduledoc """
  Microsoft.Network/vpnServerConfigurations (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VpnSite do
  @moduledoc """
  Microsoft.Network/vpnSites (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end
end

defmodule Smalt.Network.VpnSiteLink do
  @moduledoc """
  Microsoft.Network/vpnSites/vpnSiteLinks (api-version 2026-03-01)

  Projected from the smalt ARM type ontology by `mix smalt.gen.ash`.
  DO NOT EDIT — regenerate with `mix smalt.gen.ash <ontology.ttl>`.
  """

  use Ash.Resource, domain: Smalt.Network, data_layer: Ash.DataLayer.Ets

  attributes do
    attribute(:arm_id, :string, primary_key?: true, allow_nil?: false)
    attribute(:name, :string)
    attribute(:location, :string)
    attribute(:tags, :map, default: %{})
    attribute(:properties, :map, default: %{})
    attribute(:provisioning_state, :string, default: "Succeeded")
  end

  actions do
    defaults([:read])
    read(:get_by_arm_id, get_by: [:arm_id])

    create :arm_put do
      accept([:arm_id, :name, :location, :tags, :properties])
      upsert?(true)
    end

    destroy(:arm_delete)
  end

  relationships do
    belongs_to :parent, Smalt.Network.VpnSite do
      destination_attribute(:arm_id)
      attribute_writable?(false)
    end
  end
end
