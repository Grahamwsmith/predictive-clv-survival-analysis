import http.server
import socketserver
import webbrowser
import threading
import os
import time

PORT = 8000
# Serve from the current directory where the script is located
DIRECTORY = os.path.dirname(os.path.abspath(__file__))

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=DIRECTORY, **kwargs)
    
    # Suppress verbose terminal logging
    def log_message(self, format, *args):
        pass

def start_server():
    # Allow port to be reused quickly
    socketserver.TCPServer.allow_reuse_address = True
    with socketserver.TCPServer(("", PORT), Handler) as httpd:
        print(f"Server spun up successfully.")
        httpd.serve_forever()

if __name__ == "__main__":
    print("Launching Pulse Analytics Dashboard...")
    server_thread = threading.Thread(target=start_server, daemon=True)
    server_thread.start()
    
    time.sleep(1) # Give server a second to start
    url = f"http://localhost:{PORT}/dashboard/index.html"
    print(f"Opening browser to: {url}")
    
    # Attempt to open the default web browser automatically
    webbrowser.open(url)
    
    try:
        print("Dashboard is live! Press Ctrl+C in this terminal to stop the server.")
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        print("\nShutting down server. Have a great day!")
