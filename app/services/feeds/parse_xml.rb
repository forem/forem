module Feeds
  # Feedjira's SAX backend (sax-machine) parses with entity replacement
  # enabled, so a DTD could declare external entities that libxml2 resolves
  # (XXE). Feeds never need a DTD, so any document that declares one is refused.
  class ParseXml
    class UnsafeXmlError < StandardError; end

    def self.call(xml)
      raise UnsafeXmlError, "XML document type declarations are not allowed" if declares_dtd?(xml)

      Feedjira.parse(xml)
    end

    # Parsed without entity substitution, DTD loading or network access, so
    # libxml2 resolves the declared encoding and only a real prolog DTD counts
    # (a "<!DOCTYPE" inside CDATA does not).
    def self.declares_dtd?(xml)
      return false unless xml.is_a?(String)

      document = Nokogiri::XML(xml, nil, nil, Nokogiri::XML::ParseOptions::DEFAULT_XML)
      document.internal_subset.present? || document.external_subset.present?
    end
  end
end
