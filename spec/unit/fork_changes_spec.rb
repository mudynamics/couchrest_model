# encoding: utf-8
#
# Regression specs for the changes this fork (mudynamics) made on top of
# couchrest/couchrest_model, starting at commit c4c1281:
#
#   * CF-6140  Extend CouchRest::Model::Base (build_from_database, exists?,
#              update_column, retry_on_conflict, purge, change_type,
#              safe_reload, has_many associations, _attachments alias)
#   * CF-6424  Fix creation of documents on conflict
#   * CF-8004  ActiveModel 5.2 / clearing changes after save
#   * CF-XX    Fix properties inheritance
#   * CF-14801 update_columns / run_without_callbacks (no endless recursion
#              when saving has_many associations)
#
# The specs only rely on the public behaviour so that they run unchanged on
# both the fork's `develop` branch and on the branch synced with upstream.

require 'spec_helper'

class ForkPerson < CouchRest::Model::Base
  use_database DB
  property :name, String
  property :secret, String, :protected => true
  property :locked, String, :read_only => true
  design { view :by_name }
end

class ForkEmployee < ForkPerson
  property :salary, Integer
end

class ForkIntern < ForkEmployee
  property :school, String
end

class ForkCallbackDoc < CouchRest::Model::Base
  use_database DB
  property :name, String
  property :counter, Integer, :default => 0

  before_save :track_before_save
  after_save :track_after_save
  before_create :track_before_create
  before_update :track_before_update

  def calls
    @calls ||= []
  end

  def track_before_save;   calls << :before_save;   end
  def track_after_save;    calls << :after_save;    end
  def track_before_create; calls << :before_create; end
  def track_before_update; calls << :before_update; end
end

class ForkValidated < CouchRest::Model::Base
  use_database DB
  property :name, String
  property :note, String
  validates_presence_of :name
end

class ForkUnique < CouchRest::Model::Base
  use_database DB
  unique_id :name
  property :name, String
  property :note, String
end

class ForkPet < CouchRest::Model::Base
  use_database DB
  property :name, String
  property :owner_id, String
  # Lookups use a composite key: [name, owner_id]
  find_by_attributes :name, :owner_id
  design do
    view :by_name_and_owner_id
    view :by_owner_id
  end
end

class ForkOwner < CouchRest::Model::Base
  use_database DB
  property :name, String
  has_many :pets, :class_name => 'ForkPet', :foreign_key => 'owner_id', :collection_of => 'pet_ids'
end

class ForkDestroyingOwner < CouchRest::Model::Base
  use_database DB
  property :name, String
  has_many :pets, :class_name => 'ForkPet', :foreign_key => 'owner_id',
                  :collection_of => 'pet_ids', :dependent => :destroy
end

class ForkNullifyingOwner < CouchRest::Model::Base
  use_database DB
  property :name, String
  has_many :pets, :class_name => 'ForkPet', :foreign_key => 'owner_id',
                  :collection_of => 'pet_ids', :dependent => :nullify
end

describe "mudynamics fork changes" do

  # ---------------------------------------------------------------------------
  describe "property inheritance" do
    it "should inherit the properties of the parent" do
      names = ForkEmployee.properties.map { |p| p.name.to_s }
      expect(names).to include('name', 'salary')
    end

    it "should inherit through several levels" do
      names = ForkIntern.properties.map { |p| p.name.to_s }
      expect(names).to include('name', 'salary', 'school')
    end

    it "should not leak subclass properties into the parent" do
      parent = ForkPerson.properties.map { |p| p.name.to_s }
      expect(parent).not_to include('salary')
      expect(parent).not_to include('school')
      expect(ForkPerson.properties_by_name.keys).not_to include('salary')
      expect(ForkEmployee.properties_by_name.keys).not_to include('school')
    end

    it "should not share the properties collection between siblings" do
      a = Class.new(ForkPerson)
      b = Class.new(ForkPerson)
      a.property :only_in_a, String
      expect(a.properties.map { |p| p.name.to_s }).to include('only_in_a')
      expect(b.properties.map { |p| p.name.to_s }).not_to include('only_in_a')
      expect(b.properties_by_name.keys).not_to include('only_in_a')
    end

    it "should be able to use inherited and own properties on an instance" do
      emp = ForkEmployee.new(:name => 'Bob', :salary => 10)
      expect(emp.name).to eql('Bob')
      expect(emp.salary).to eql(10)
    end
  end

  # ---------------------------------------------------------------------------
  describe ".build_from_database" do
    it "should build an instance of the receiver when no type is present" do
      doc = ForkPerson.build_from_database('name' => 'Alice')
      expect(doc).to be_a(ForkPerson)
      expect(doc.name).to eql('Alice')
    end

    it "should build an instance of the receiver when the type matches" do
      doc = ForkPerson.build_from_database('type' => 'ForkPerson', 'name' => 'Alice')
      expect(doc.class).to eql(ForkPerson)
    end

    it "should build the subclass named in the type field" do
      doc = ForkPerson.build_from_database('type' => 'ForkEmployee', 'name' => 'Bob', 'salary' => 5)
      expect(doc.class).to eql(ForkEmployee)
      expect(doc.salary).to eql(5)
    end

    it "should return nil when the type cannot be resolved" do
      expect(ForkPerson.build_from_database('type' => 'NoSuchForkClass', 'name' => 'x')).to be_nil
    end

    it "should set protected and read only attributes straight from the database" do
      doc = ForkPerson.build_from_database('name' => 'Alice', 'secret' => 's', 'locked' => 'l')
      expect(doc.secret).to eql('s')
      expect(doc.locked).to eql('l')
    end

    it "should ignore protected and read only attributes on normal instantiation" do
      doc = ForkPerson.new('name' => 'Alice', 'secret' => 's', 'locked' => 'l')
      expect(doc.secret).to be_nil
      expect(doc.locked).to be_nil
    end

    it "should yield the new instance to a block" do
      yielded = nil
      doc = ForkPerson.build_from_database('name' => 'Alice') { |d| yielded = d }
      expect(yielded).to equal(doc)
    end

    it "should not mark data coming from the database as changed" do
      doc = ForkPerson.build_from_database('name' => 'Alice')
      expect(doc.changed?).to eq(false)
    end
  end

  # ---------------------------------------------------------------------------
  describe ".exists?" do
    it "should be true for a stored document of the same type" do
      doc = ForkPerson.create!(:name => 'Alice')
      expect(ForkPerson.exists?(doc.id)).to eq(true)
    end

    it "should be false for a stored document of another type" do
      doc = ForkValidated.create!(:name => 'Alice')
      expect(ForkPerson.exists?(doc.id)).to eq(false)
    end

    it "should be false for a missing document" do
      expect(ForkPerson.exists?('does-not-exist')).to eq(false)
    end
  end

  # ---------------------------------------------------------------------------
  describe "dirty tracking after saving" do
    it "should have no changes after create" do
      doc = ForkPerson.new(:name => 'Alice')
      doc.name = 'Alicia'
      expect(doc.changed?).to eq(true)
      doc.save
      expect(doc.changed?).to eq(false)
    end

    it "should have no changes after an update" do
      doc = ForkPerson.create!(:name => 'Alice')
      doc.name = 'Alicia'
      expect(doc.changed?).to eq(true)
      expect(doc.save).to be_present
      expect(doc.changed?).to eq(false)
    end

    it "should not touch the database when nothing changed" do
      doc = ForkPerson.create!(:name => 'Alice')
      rev = doc.rev
      expect(doc.save).to be_present
      expect(doc.rev).to eql(rev)
      expect(ForkPerson.get(doc.id).rev).to eql(rev)
    end

    it "should clear changes after update_attributes" do
      doc = ForkPerson.create!(:name => 'Alice')
      doc.update_attributes(:name => 'Alicia')
      expect(doc.changed?).to eq(false)
      expect(ForkPerson.get(doc.id).name).to eql('Alicia')
    end
  end

  # ---------------------------------------------------------------------------
  describe "#update_column" do
    it "should save the new value without running validations" do
      doc = ForkValidated.create!(:name => 'Alice', :note => 'a')
      doc.update_column(:name => '')
      expect(doc.valid?).to eq(false)
      expect(ForkValidated.get(doc.id).name).to eql('')
    end

    it "should reload the document first so concurrent changes are kept" do
      doc = ForkPerson.create!(:name => 'Alice')
      stale = ForkPerson.get(doc.id)
      doc.update_attributes(:name => 'Alicia')

      result = stale.update_column(:name => 'Alicia the second')
      expect(result).to be_present
      expect(ForkPerson.get(doc.id).name).to eql('Alicia the second')
    end

    it "should not run any callbacks" do
      doc = ForkCallbackDoc.create!(:name => 'a')
      doc.calls.clear
      doc.update_column(:name => 'b')
      expect(doc.calls).to eql([])
      expect(ForkCallbackDoc.get(doc.id).name).to eql('b')
    end

    it "should leave the instance without pending changes" do
      doc = ForkPerson.create!(:name => 'Alice')
      doc.update_column(:name => 'Alicia')
      expect(doc.changed?).to eq(false)
    end

    it "should be able to create a new document with a unique id" do
      doc = ForkUnique.new(:name => 'update-column-new')
      doc.update_column(:note => 'created')
      expect(doc.id).to eql('update-column-new')
      expect(ForkUnique.get('update-column-new').note).to eql('created')
    end
  end

  # ---------------------------------------------------------------------------
  describe "#safe_reload" do
    it "should reload the attributes from the database" do
      doc = ForkPerson.create!(:name => 'Alice')
      other = ForkPerson.get(doc.id)
      other.update_attributes(:name => 'Alicia')
      doc.safe_reload
      expect(doc.name).to eql('Alicia')
    end

    it "should swallow errors for documents that cannot be reloaded" do
      expect(ForkPerson.new(:name => 'unsaved').safe_reload).to be_nil
    end

    it "should swallow errors for deleted documents" do
      doc = ForkPerson.create!(:name => 'Alice')
      ForkPerson.get(doc.id).destroy
      expect { doc.safe_reload }.not_to raise_error
    end
  end

  # ---------------------------------------------------------------------------
  describe "#retry_on_conflict / save" do
    it "should return the result of the block" do
      expect(ForkPerson.new.retry_on_conflict { :ok }).to eql(:ok)
    end

    it "should save over a stale revision" do
      doc = ForkPerson.create!(:name => 'Alice')
      stale = ForkPerson.get(doc.id)
      doc.update_attributes(:name => 'Alicia')

      stale.name = 'Stale writer'
      expect(stale.save).to be_present
      expect(ForkPerson.get(doc.id).name).to eql('Stale writer')
    end

    it "should keep conflicting unique documents from raising" do
      first = ForkUnique.new(:name => 'conflict-doc', :note => 'first')
      expect(first.save).to be_present

      second = ForkUnique.new(:name => 'conflict-doc', :note => 'second')
      expect { second.save }.not_to raise_error
      expect(ForkUnique.get('conflict-doc')).not_to be_nil
    end

    it "should give up after the maximum number of retries" do
      doc = ForkPerson.create!(:name => 'Alice')
      doc.name = 'changed'
      expect(doc.database).to receive(:save_doc).exactly(3).times.and_raise(CouchRest::Conflict)
      expect { doc.save }.to raise_error(CouchRest::Conflict)
    end

    it "should honour a custom maximum number of retries" do
      doc = ForkPerson.create!(:name => 'Alice')
      attempts = 0
      expect {
        doc.retry_on_conflict(:max_retries => 2) do
          attempts += 1
          raise CouchRest::Conflict
        end
      }.to raise_error(CouchRest::Conflict)
      expect(attempts).to eql(2)
    end
  end

  # ---------------------------------------------------------------------------
  describe "#last_known_revision" do
    it "should return the latest revision of the document" do
      doc = ForkPerson.create!(:name => 'Alice')
      doc.update_attributes(:name => 'Alicia')
      expect(doc.last_known_revision).to eql(ForkPerson.get(doc.id).rev)
    end
  end

  # ---------------------------------------------------------------------------
  describe "#purge" do
    it "should refuse to purge a document that has not been destroyed" do
      doc = ForkPerson.create!(:name => 'Alice')
      expect(doc.purge).to eq(false)
      expect(ForkPerson.get(doc.id)).not_to be_nil
    end

    it "should purge a destroyed document" do
      doc = ForkPerson.create!(:name => 'Alice')
      doc.destroy
      expect(doc.purge).to eq(true)
      expect(ForkPerson.get(doc.id)).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  describe "#change_type" do
    it "should store the new type in the database" do
      doc = ForkPerson.create!(:name => 'Alice')
      doc.change_type('ForkEmployee')
      expect(DB.get(doc.id)['type']).to eql('ForkEmployee')
      expect(ForkPerson.get(doc.id)).to be_a(ForkEmployee)
    end
  end

  # ---------------------------------------------------------------------------
  describe "_attachments" do
    it "should be an alias of attachments" do
      doc = ForkPerson.new(:name => 'Alice')
      expect(doc._attachments).to eql(doc.attachments)
      expect(doc._attachments).to equal(doc.attachments)
    end

    it "should be stored with the document" do
      doc = ForkPerson.new(:name => 'Alice')
      file = File.open(File.join(FIXTURE_PATH, 'attachments', 'test.html'))
      doc.create_attachment(:file => file, :name => 'test.html')
      expect(doc._attachments).to have_key('test.html')
      expect(doc.save).to be_present
      expect(ForkPerson.get(doc.id)._attachments).to have_key('test.html')
    end
  end

  # ---------------------------------------------------------------------------
  describe "callbacks" do
    describe "#run_without_callbacks" do
      it "should skip callbacks inside the block" do
        doc = ForkCallbackDoc.new(:name => 'a')
        doc.run_without_callbacks { doc.save }
        expect(doc.calls).to eql([])
        expect(ForkCallbackDoc.get(doc.id)).not_to be_nil
      end

      it "should return the value of the block" do
        doc = ForkCallbackDoc.new
        expect(doc.run_without_callbacks { :result }).to eql(:result)
      end

      it "should run callbacks again afterwards" do
        doc = ForkCallbackDoc.new(:name => 'a')
        doc.run_without_callbacks { doc.save }
        doc.calls.clear
        doc.name = 'b'
        doc.save
        expect(doc.calls).to include(:before_save, :after_save, :before_update)
      end

      it "should restore callbacks when the block raises" do
        doc = ForkCallbackDoc.new(:name => 'a')
        expect { doc.run_without_callbacks { raise 'boom' } }.to raise_error('boom')
        doc.save
        expect(doc.calls).to include(:before_save, :after_save, :before_create)
      end

      it "should only affect the instance it was called on" do
        a = ForkCallbackDoc.new(:name => 'a')
        b = ForkCallbackDoc.new(:name => 'b')
        a.run_without_callbacks { b.save }
        expect(b.calls).to include(:before_save, :after_save)
      end
    end

    it "should still run callbacks on a normal save" do
      doc = ForkCallbackDoc.new(:name => 'a')
      doc.save
      expect(doc.calls).to include(:before_save, :before_create, :after_save)
    end
  end

  # ---------------------------------------------------------------------------
  describe "#update_columns" do
    it "should persist the values" do
      doc = ForkCallbackDoc.create!(:name => 'a')
      doc.update_columns(:name => 'b', :counter => 5)
      stored = ForkCallbackDoc.get(doc.id)
      expect(stored.name).to eql('b')
      expect(stored.counter).to eql(5)
    end

    it "should skip all callbacks" do
      doc = ForkCallbackDoc.create!(:name => 'a')
      doc.calls.clear
      doc.update_columns(:name => 'b')
      expect(doc.calls).to eql([])
    end

    it "should run callbacks again on the next save" do
      doc = ForkCallbackDoc.create!(:name => 'a')
      doc.update_columns(:name => 'b')
      doc.calls.clear
      doc.name = 'c'
      doc.save
      expect(doc.calls).to include(:before_save, :after_save)
    end

    it "should still respect protected attributes" do
      doc = ForkPerson.create!(:name => 'a')
      doc.update_columns(:name => 'b', :secret => 'hidden')
      stored = ForkPerson.get(doc.id)
      expect(stored.name).to eql('b')
      expect(stored.secret).to be_nil
    end
  end

  # ---------------------------------------------------------------------------
  describe "has_many associations" do
    describe "class level helpers" do
      it "should keep track of the declared associations" do
        expect(ForkOwner.has_many_associations).to eql([:pets])
        expect(ForkPerson.has_many_associations).to eql([])
      end

      it "should keep the associations of each class separate" do
        expect(ForkDestroyingOwner.has_many_associations).to eql([:pets])
        expect(ForkNullifyingOwner.has_many_associations).to eql([:pets])
      end

      it "should create a property for the collection of ids" do
        expect(ForkOwner.properties_by_name.keys).to include('pet_ids')
        expect(ForkOwner.new.pet_ids).to eql([])
      end

      it "should define the association reader and writer" do
        owner = ForkOwner.new
        expect(owner).to respond_to(:pets)
        expect(owner).to respond_to(:pets=)
      end

      it "should expose the attributes used to look up associated records" do
        expect(ForkPet.find_by_attributes).to eql(['name', 'owner_id'])
      end
    end

    describe ".find_by / .find_or_initialize_by" do
      it "should find a stored record by the configured attributes" do
        pet = ForkPet.create!(:name => 'find-me', :owner_id => 'o1')
        expect(ForkPet.find_by('name' => 'find-me', 'owner_id' => 'o1').id).to eql(pet.id)
      end

      it "should return nil for a blank lookup value" do
        expect(ForkPet.find_by('name' => '', 'owner_id' => 'o1')).to be_nil
        expect(ForkPet.find_by('name' => 'x', 'owner_id' => nil)).to be_nil
      end

      it "should find an existing record by id" do
        pet = ForkPet.create!(:name => 'by-id')
        expect(ForkPet.find_or_initialize_by('id' => pet.id).id).to eql(pet.id)
        expect(ForkPet.find_or_initialize_by('_id' => pet.id).id).to eql(pet.id)
      end

      it "should find an existing record by attributes" do
        pet = ForkPet.create!(:name => 'by-attributes', :owner_id => 'o2')
        found = ForkPet.find_or_initialize_by(:name => 'by-attributes', :owner_id => 'o2')
        expect(found.id).to eql(pet.id)
      end

      it "should build a new record when nothing was found" do
        pet = ForkPet.find_or_initialize_by(:name => 'brand-new')
        expect(pet).to be_new
        expect(pet.name).to eql('brand-new')
      end
    end

    describe "autosave" do
      it "should save the associated records with the foreign key" do
        owner = ForkOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Rex' }, { :name => 'Tom' }]
        expect(owner.save).to be_present

        pets = ForkPet.by_owner_id.key(owner.id).to_a
        expect(pets.map(&:name)).to match_array(['Rex', 'Tom'])
      end

      it "should store the ids of the associated records on the owner" do
        owner = ForkOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Rex' }, { :name => 'Tom' }]
        owner.save

        stored = ForkOwner.get(owner.id)
        expect(stored.pet_ids).to match_array(owner.pets.map(&:id))
        expect(stored.pet_ids.length).to eql(2)
      end

      it "should not run the owner callbacks again when storing the ids" do
        # CF-14801: storing the ids with update_attributes ended up in an
        # endless recursion of save callbacks.
        calls = 0
        klass = Class.new(CouchRest::Model::Base) do
          use_database DB
          def self.name; 'ForkRecursiveOwner'; end
          property :name, String
          has_many :pets, :class_name => 'ForkPet', :foreign_key => 'owner_id', :collection_of => 'pet_ids'
        end
        klass.send(:after_save, lambda { |_| calls += 1; raise 'endless recursion' if calls > 5 })
        owner = klass.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Rex' }]
        expect { owner.save }.not_to raise_error
        expect(calls).to eql(1)
      end

      it "should load the associated records from the database" do
        owner = ForkOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Rex' }]
        owner.save

        fresh = ForkOwner.get(owner.id)
        expect(fresh.pets.map(&:name)).to eql(['Rex'])
        expect(fresh.pets.first).to be_a(ForkPet)
      end

      it "should return an empty list when there are no associated records" do
        owner = ForkOwner.create!(:name => 'Lonely')
        expect(owner.pets).to eql([])
      end

      it "should reuse existing records when assigning by attributes" do
        owner = ForkOwner.create!(:name => 'Olivia')
        existing = ForkPet.create!(:name => 'Rex', :owner_id => owner.id)
        owner.pets = [{ :name => 'Rex' }]
        expect(owner.pets.first.id).to eql(existing.id)
        owner.save
        expect(ForkPet.by_owner_id.key(owner.id).to_a.length).to eql(1)
      end
    end

    describe "#changed?" do
      it "should not be changed when neither the owner nor its children changed" do
        owner = ForkOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Rex' }]
        owner.save
        fresh = ForkOwner.get(owner.id)
        expect(fresh.changed?).to eq(false)
        expect(fresh.associated_changed?).to eq(false)
      end

      it "should be changed when one of the associated records changed" do
        owner = ForkOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Rex' }]
        owner.save
        fresh = ForkOwner.get(owner.id)
        fresh.pets.first.name = 'Renamed'
        expect(fresh.associated_changed?).to eq(true)
        expect(fresh.changed?).to eq(true)
      end

      it "should be changed when the owner itself changed" do
        owner = ForkOwner.create!(:name => 'Olivia')
        owner.name = 'Olga'
        expect(owner.changed?).to eq(true)
      end
    end

    describe ":dependent" do
      it "should destroy the associated records with :destroy" do
        owner = ForkDestroyingOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Doomed' }]
        owner.save
        pet_id = owner.pets.first.id
        expect(ForkPet.get(pet_id)).not_to be_nil

        owner.destroy
        expect(ForkPet.get(pet_id)).to be_nil
      end

      it "should nullify the foreign key with :nullify" do
        owner = ForkNullifyingOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Survivor' }]
        owner.save
        pet_id = owner.pets.first.id
        expect(ForkPet.get(pet_id).owner_id).to eql(owner.id)

        owner.destroy
        survivor = ForkPet.get(pet_id)
        expect(survivor).not_to be_nil
        expect(survivor.owner_id).to be_nil
      end

      it "should leave the associated records alone without :dependent" do
        owner = ForkOwner.new(:name => 'Olivia')
        owner.pets = [{ :name => 'Untouched' }]
        owner.save
        pet_id = owner.pets.first.id

        owner.destroy
        expect(ForkPet.get(pet_id).owner_id).to eql(owner.id)
      end
    end
  end
end
