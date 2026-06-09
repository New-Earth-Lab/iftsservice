Hsm.add_state!(sm, name = :Waiting, ancestor=:Top)
Hsm.add_state!(sm, name = :Connected, ancestor=:Top)
Hsm.add_state!(sm, name = :Error, ancestor=:Top)
Hsm.add_state!(sm, name = :Exited, ancestor=:Top)

Hsm.on_initial!(sm, :Top) do 
    Hsm.transition!(sm, :Waiting)
end
Hsm.on_initial!(sm, :Connected) do 
    GC.gc(true)
end

Hsm.on_event!(sm, :Top, :Error) do 
    Hsm.transition!(sm, :Error)
end

Hsm.on_event!(sm, :Error, :Reset) do payload
    Hsm.transition!(sm, :Waiting)
    return Hsm.Handled
end
Hsm.on_event!(sm, :Connected, :Reset) do payload
    Hsm.transition!(sm, :Waiting)
    return Hsm.Handled
end

Hsm.on_event!(sm, :Top, :Exit) do payload
    Hsm.transition!(sm, :Exited)
    return Hsm.Handled
end


Hsm.on_entry!(sm, :Exited) do 
    @info "Exiting."
    exit(0)
end


Hsm.on_entry!(sm, :Error) do 
    @error "error state"
end