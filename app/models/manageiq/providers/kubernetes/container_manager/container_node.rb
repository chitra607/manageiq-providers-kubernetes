class ManageIQ::Providers::Kubernetes::ContainerManager::ContainerNode < ::ContainerNode
  supports :capture
  supports :update

  def self.display_name(number = 1)
    n_('Container Node', 'Container Nodes', number)
  end

  def raw_update_container_node(options = {})
    labels = options["labels"] || {}
    annotations = options["annotations"] || {}
    max_container_groups = options["max_container_groups"]
    schedulable = options["schedulable"]

    raise ArgumentError, _("Labels must be a hash") unless labels.is_a?(Hash)
    raise ArgumentError, _("Annotations must be a hash") unless annotations.is_a?(Hash)

    client = ext_management_system.connect(:service => :kubernetes)
    current_node = client.get_node(name)
    current_labels = current_node.metadata.labels&.to_h || {}
    current_annotations = current_node.metadata.annotations&.to_h || {}
    patch_data = build_node_metadata_patch(labels, annotations, current_labels, current_annotations)

    unless schedulable.nil?
      patch_data["spec"] = {"unschedulable" => !schedulable}
    end

    if patch_data.empty?
      return {:ems_ref => current_node.metadata.uid, :name => current_node.metadata.name}
    end

    result = client.patch_node(name, patch_data)
    {:ems_ref => result.metadata.uid, :name => result.metadata.name}

  rescue Kubeclient::ResourceNotFoundError => e
    raise MiqException::Error, _("Node '%{name}' not found") % {:name => name}
  rescue Kubeclient::HttpError => e
    error_message = case e.error_code
                    when 422 then "Invalid node update: #{e.message}"
                    when 403 then "Permission denied: #{e.message}"
                    when 409 then "Conflict: Node was modified by another process"
                    else e.message
                    end
    raise MiqException::Error, "Kubernetes API error: #{error_message}"
  rescue => e
    raise MiqException::Error, "Failed to update node: #{e.message}"
  end

  def get_node_metadata
    client = ext_management_system.connect(:service => :kubernetes)
    current_node = client.get_node(name)

    {
      labels: current_node.metadata.labels&.to_h || {},
      annotations: current_node.metadata.annotations&.to_h || {},
      addresses: current_node.status.addresses&.map {|addr| {:type => addr.type, :address => addr.address}} || [],
      schedulable: !current_node.spec.unschedulable
    }
  rescue => e
    {labels: {}, annotations: {}, addresses: {}, schedulable: nil}
  end

  def build_node_metadata_patch(labels, annotations, current_labels, current_annotations)
    patch_data = {}
    if labels != current_labels
      labels_patch = build_node_labels_patch(labels, current_labels)
      if labels_patch.any?
        patch_data["metadata"] = {"labels" => labels_patch}
      end
    end

    if annotations != current_annotations
      annotations_patch = build_node_annotations_patch(annotations, current_annotations)
      if annotations_patch.any?
        patch_data["metadata"] ||= {}
        patch_data["metadata"]["annotations"] = annotations_patch
      end
    end
    patch_data
  end

  def build_node_labels_patch(new_labels, current_labels)
    labels_patch = {}
    current_labels.each do |key, value|
      unless system_managed_node_label?(key)
        labels_patch[key] = nil
      end
    end

    new_labels.each do |key, value|
      labels_patch[key] = value
    end
    labels_patch
  end

  def build_node_annotations_patch(new_annotations, current_annotations)
    annotations_patch = {}
    system_annotations = filter_system_node_annotations(current_annotations)

    current_annotations.each do |key, value|
      unless system_annotations.key?(key)
        annotations_patch[key] = nil
      end
    end

    system_annotations.each {|key, value| annotations_patch[key] = value}
    new_annotations.each do |key, value|
      annotations_patch[key] = value
    end
    annotations_patch
  end

  def filter_system_node_annotations(annotations)
    system_prefixes = [
      'kubernetes.io/',
      'k8s.io/',
      'node.kubernetes.io/',
      'alpha.kubernetes.io/',
      'beta.kubernetes.io/',
      'scheduler.alpha.kubernetes.io/',
      'volumes.kubernetes.io/',
      'csi.volume.kubernetes.io/',
      'openshift.io/',
      'kubectl.kubernetes.io/',
      'control-plane.alpha.kubernetes.io/',
      'flannel.alpha.coreos.com/',
      'projectcalico.org/',
      'cni.projectcalico.org/',
      'eks.amazonaws.com/',
      'cloud.google.com/',
      'gke.io/',
      'azure.com/',
      'kops.k8s.io/'
    ]

    system_annotations = annotations.select do |key, _value|
      system_prefixes.any? {|prefix| key.start_with?(prefix)}
    end
    system_annotations
  end

  def system_managed_node_label?(key)
    protected = key.start_with?('kubernetes.io/hostname') ||
                key.start_with?('kubernetes.io/arch') ||
                key.start_with?('kubernetes.io/os') ||
                key.start_with?('node.kubernetes.io/instance-type')
    protected
  end
end
