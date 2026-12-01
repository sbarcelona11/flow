# frozen_string_literal: true

class RunnableWorkflowResource < ApplicationResource
  typelize :number
  attribute :id do |option|
    option.id
  end

  typelize :string
  attribute :name do |option|
    option.name
  end

  typelize "Array<{ name: string; label: string; type: string; required: boolean; default: string | number | boolean | null }>"
  attribute :inputs do |option|
    option.inputs.map { |input| input.slice(:name, :label, :type, :required, :default) }
  end

  typelize "Array<{ stepKey: string; stepName: string; outputName: string; type: string }>"
  attribute :outputs do |option|
    option.outputs.map(&:to_h)
  end

  typelize "'read' | 'write' | 'send' | 'irreversible'"
  attribute :effect do |option|
    option.effect
  end

  typelize "{ cents: number; agents: boolean }"
  attribute :estimate do |option|
    option.estimate
  end
end
