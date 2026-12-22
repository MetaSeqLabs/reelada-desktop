# SPDX-License-Identifier: GPL-3.0-only
require 'json'

class UniqueTable < Hash
  def []=(key, value)
    abort "Duplicate locale key: #{key}" if key?(key)
    super
  end
end

dir = ARGV.fetch(0, 'Sources/ClipRayDesktop/locales')
tags = %w[en zh-Hans zh-Hant ja ko de fr es pt-BR ru]
abort 'Unexpected locale files' unless Dir.children(dir).sort == tags.map { |tag| tag + '.json' }.sort
keys = File.readlines('script/locale-keys.txt', chomp: true)
baseline = nil
tags.each do |tag|
  path = File.join(dir, tag + '.json')
  abort "Unsafe language file: #{tag}" unless File.file?(path) && !File.symlink?(path)
  table = JSON.parse(File.read(path), object_class: UniqueTable)
  abort "Unexpected locale keys: #{tag}" unless table.keys.sort == keys
  baseline ||= table
  table.each do |key, value|
    abort "Invalid locale: #{tag} #{key}" unless value.is_a?(String) && !value.strip.empty? &&
      value.scan(/\{\w+\}/).sort == baseline[key].scan(/\{\w+\}/).sort
  end
end

def plist(key)
  IO.popen(['plutil', '-extract', key, 'raw', 'script/Info.plist'], &:read).strip
end

version = plist('CFBundleShortVersionString') + '-dev.' + plist('CFBundleVersion')
abort 'Candidate version mismatch' unless plist('ReeladaVersion') == version && %w[README.md README.zh-CN.md CHANGELOG.md].all? { |file| File.file?(file) && File.foreach(file).find { |line| line.match?(/\d+\.\d+\.\d+-dev\.\d+/) }.to_s[/\d+\.\d+\.\d+-dev\.\d+/] == version }
puts "#{version}: #{tags.size} languages, #{keys.size} keys"
